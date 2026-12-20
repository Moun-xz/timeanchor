import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../accounts/profile.dart';

/// AI 服务调用失败。
///
/// 之前这里是把错误**当成正文 yield 出去**（`'[请求失败 (401): ...]'`），
/// 结果调用方拿到的是一段"看起来像复盘"的文本，照样渲染、照样给点赞踩，
/// 而 `status == 'error'` 那条分支永远走不到。
/// 现在统一抛这个异常，由 UI 进入错误态并给「重试」。
class LlmException implements Exception {
  const LlmException(
    this.message, {
    this.statusCode,
    this.retryable = false,
  });

  final String message;

  /// HTTP 状态码；网络错误/超时为空。
  final int? statusCode;

  /// 是否值得换一种请求方式重试（目前用于「SSE 失败后改非流式」）。
  final bool retryable;

  @override
  String toString() => message;
}

/// 一条对话消息。role: 'user' / 'assistant' / 'system'
class ChatTurn {
  const ChatTurn({required this.role, required this.content});
  final String role;
  final String content;
}

/// 大模型复盘服务。
///
/// 三条通道，按优先级：
///
/// 1. **用户自填 Key**：设置页里填了 Key 就用它，方便用户带自己账号。
///    用户显式配置的 Key 必须优先于代理/内置 Key，否则用户改了配置却不生效。
///
/// 2. **统一代理**：请求发到自己的转发服务，由服务端持密钥。
///    地址通过 `--dart-define=LLM_PROXY_URL=https://...` 注入。
///
/// 3. **编译期内置密钥**：`--dart-define=LLM_API_KEY=sk-xxx` 或
///    `--dart-define=DEEPSEEK_API_KEY=sk-xxx` 注入。
///    演示/评审版本用这条，让用户零配置就能用 AI 复盘。
///    注意它可被反编译提取，应单独申请并设额度上限。
///
/// 所有通道最终都返回 OpenAI 兼容格式：流式走 SSE，非流式走
/// `choices[0].message.content`。流式通道在「200 但没有任何内容」或
/// 5xx 时会自动降级为非流式重试，解决部分网络/代理把 SSE 缓冲到断流后
/// 用户看到空回复的问题。
class LlmService {
  LlmService._();

  static String get _apiKeyPrefKey => Profile.key('bailian_api_key');
  static String get _proxyUrlPrefKey => Profile.key('llm_proxy_url');
  static String get _providerPrefKey => Profile.key('llm_provider');

  /// 直连百炼（OpenAI 兼容模式）
  static const String _bailianUrl =
      'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions';

  /// DeepSeek（同样是 OpenAI 兼容接口，SSE 格式一致）
  static const String _deepseekUrl =
      'https://api.deepseek.com/chat/completions';

  /// 支持的 AI 服务商。
  ///
  /// 两家都是 OpenAI 兼容的 /chat/completions，所以 SSE 解析逻辑完全共用，
  /// 区别只在 base url 和默认模型名。
  static const Map<String, ({String label, String url, String model})>
      _providers = {
    'bailian': (
      label: '阿里云百炼',
      url: _bailianUrl,
      model: 'qwen-turbo',
    ),
    'deepseek': (
      label: 'DeepSeek',
      url: _deepseekUrl,
      model: 'deepseek-chat',
    ),
  };

  /// 服务商展示名（设置页用）
  static String providerLabel(String id) =>
      _providers[id]?.label ?? _providers['bailian']!.label;
  static List<String> get providerIds => _providers.keys.toList();

  /// 编译期注入的代理地址；为空表示未部署代理。
  static const String _builtinProxyUrl = String.fromEnvironment(
    'LLM_PROXY_URL',
    defaultValue: '',
  );

  /// 编译期注入的内置密钥。
  ///
  /// 支持两个变量，优先级 `LLM_API_KEY` > `DEEPSEEK_API_KEY`：
  /// - `--dart-define=LLM_API_KEY=sk-xxx`（兼容旧命令）
  /// - `--dart-define=DEEPSEEK_API_KEY=sk-xxx`
  ///
  /// **密钥不写进源码/仓库**，只通过构建环境注入；演示包用完应撤销。
  static const String _envLlmKey = String.fromEnvironment(
    'LLM_API_KEY',
    defaultValue: '',
  );
  static const String _envDeepSeekKey = String.fromEnvironment(
    'DEEPSEEK_API_KEY',
    defaultValue: '',
  );

  /// 当前生效的内置 Key（LLM_API_KEY 优先，其次 DEEPSEEK_API_KEY）。
  static String get _builtinApiKey =>
      _envLlmKey.isNotEmpty ? _envLlmKey : _envDeepSeekKey;

  /// 是否只注入了 DeepSeek 专用变量（用于默认服务商推断）。
  static bool get _builtinIsDeepSeekOnly =>
      _envLlmKey.isEmpty && _envDeepSeekKey.isNotEmpty;

  /// 当前选中的服务商。可用 `--dart-define=LLM_PROVIDER=deepseek` 覆盖。
  static const String _builtinProvider = String.fromEnvironment(
    'LLM_PROVIDER',
    defaultValue: '',
  );

  static Future<String> getProvider() async {
    // 专用 DeepSeek 变量注入时，强制走 DeepSeek，避免默认百炼把
    // DeepSeek Key 发到 DashScope 造成 401。
    if (_builtinIsDeepSeekOnly) return 'deepseek';

    // 旧版 LLM_API_KEY 默认按百炼处理；如果显式指定了 LLM_PROVIDER，
    // 以构建配置为准。
    if (_builtinApiKey.isNotEmpty) {
      if (_builtinProvider.isNotEmpty &&
          _providers.containsKey(_builtinProvider)) {
        return _builtinProvider;
      }
      return 'bailian';
    }

    // 用户显式选择优先。原实现让编译期 LLM_PROVIDER 永远压过用户选择，
    // 导致设置页切到 DeepSeek 后实际仍请求百炼。
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_providerPrefKey);
    if (saved != null && _providers.containsKey(saved)) return saved;

    if (_builtinProvider.isNotEmpty &&
        _providers.containsKey(_builtinProvider)) {
      return _builtinProvider;
    }
    // 默认 DeepSeek：当前发布配置和评测 Key 都按 DeepSeek 提供；
    // 百炼仍可在设置页显式选择。
    return 'deepseek';
  }

  static Future<void> saveProvider(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_providerPrefKey, id);
  }

  /// 解析本次请求的地址、鉴权头、模型和通道名。
  ///
  /// 通道优先级（从高到低）：
  /// 1. 用户自填 Key —— 用户显式配置必须生效；
  /// 2. 代理地址；
  /// 3. 编译期内置 Key。
  ///
  /// 原实现把「内置 Key」放在最前，导致演示包里用户填了自己的 Key 也被忽略，
  /// 设置页却显示「使用你填写的 Key」——这是典型的「改配置没反应」。
  static Future<
      ({
        String url,
        Map<String, String> headers,
        String model,
        String channel,
      })> _resolveEndpoint({String? model}) async {
    final provider = await getProvider();
    final p = _providers[provider] ?? _providers['deepseek']!;
    // 编译期可用 LLM_MODEL 覆盖模型名；调用方参数优先级最高。
    const modelOverride = String.fromEnvironment('LLM_MODEL', defaultValue: '');
    final targetModel = model ?? (modelOverride.isEmpty ? p.model : modelOverride);

    final userKey = (await getApiKey())?.trim() ?? '';
    final proxyUrl = await getProxyUrl();
    final builtinKey = _builtinApiKey;

    final headers = <String, String>{'Content-Type': 'application/json'};

    if (userKey.isNotEmpty) {
      headers['Authorization'] = 'Bearer $userKey';
      return (
        url: p.url,
        headers: headers,
        model: targetModel,
        channel: '用户 Key · ${p.label}',
      );
    }

    if (proxyUrl.isNotEmpty) {
      headers['X-Client'] = 'timeanchor-android/1.0';
      return (
        url: proxyUrl,
        headers: headers,
        model: targetModel,
        channel: '内置代理',
      );
    }

    if (builtinKey.isNotEmpty) {
      headers['Authorization'] = 'Bearer $builtinKey';
      return (
        url: p.url,
        headers: headers,
        model: targetModel,
        channel: '内置 Key · ${p.label}',
      );
    }

    throw const LlmException(
      '未配置 AI 服务，请到「设置 → AI 复盘服务」填写 API Key，'
      '或使用 --dart-define=DEEPSEEK_API_KEY=... 构建。',
    );
  }

  // ─── 配置读写 ───

  /// 读取用户自填的百炼 API Key
  static Future<String?> getApiKey() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_apiKeyPrefKey);
  }

  static Future<void> saveApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_apiKeyPrefKey, key.trim());
  }

  static Future<void> clearApiKey() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_apiKeyPrefKey);
  }

  /// 读取代理地址（设置页覆盖优先，其次编译期注入）
  static Future<String> getProxyUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final override = prefs.getString(_proxyUrlPrefKey);
    if (override != null && override.trim().isNotEmpty) return override.trim();
    return _builtinProxyUrl;
  }

  static Future<void> saveProxyUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    if (url.trim().isEmpty) {
      await prefs.remove(_proxyUrlPrefKey);
    } else {
      await prefs.setString(_proxyUrlPrefKey, url.trim());
    }
  }

  /// 当前是否可用：有代理，或内置密钥，或用户自己配了 Key。
  static Future<bool> isReady() async {
    if (_builtinApiKey.isNotEmpty) return true;
    final proxy = await getProxyUrl();
    if (proxy.isNotEmpty) return true;
    final key = await getApiKey();
    return key != null && key.isNotEmpty;
  }

  /// 使用当前配置做一次最小请求，确认地址、Key、模型和网络都可用。
  static Future<void> testConnection() async {
    final stream = _streamChatMessages([
      {
        'role': 'system',
        'content': '这是连接测试。只回复“连接成功”。',
      },
      {
        'role': 'user',
        'content': '请确认连接。',
      },
    ]);

    await for (final chunk in stream.timeout(const Duration(seconds: 90))) {
      if (chunk.trim().isNotEmpty) return;
    }
    throw const LlmException('AI 服务没有返回内容，请检查模型名称和服务状态。');
  }

  // ─── 目标复盘 ───

  /// 生成目标 AI 复盘（流式），每次 emit 一段增量文本。
  ///
  /// [lastReviewDisliked]：用户对上一版复盘点了 👎 时为 true，
  /// 会注入「上版太空泛」的提醒，让这次输出更具体——
  /// 这是「反馈回流迭代提示词」承诺的实际实现。
  static Stream<String> streamGoalReview({
    required String goalName,
    required int totalMinutes,
    required int effectiveMinutes,
    required int screenOffMinutes,
    required List<String> topDistractionApps,
    required List<String> topEffectiveApps,
    bool lastReviewDisliked = false,
    String? model,
  }) {
    return _streamChat(
      systemPrompt: _systemPrompt,
      userPrompt: buildGoalReviewPrompt(
        goalName: goalName,
        totalMinutes: totalMinutes,
        effectiveMinutes: effectiveMinutes,
        screenOffMinutes: screenOffMinutes,
        topDistractionApps: topDistractionApps,
        topEffectiveApps: topEffectiveApps,
        lastReviewDisliked: lastReviewDisliked,
      ),
      model: model,
    );
  }

  /// 生成「今日 AI 洞察」（流式）。
  ///
  /// 和目标复盘共用同一套通道与解析逻辑，只是换 prompt。
  /// 结果作为小智聊天流里的第一条助手消息展示，按天缓存，可随时重新生成。
  static Stream<String> streamDailyInsight({
    required int totalMinutes,
    required int effectiveMinutes,
    required int leisureMinutes,
    required List<MapEntry<String, int>> topApps,
    required int goalCount,
    required int completedCount,
    int? diffFromYesterdayMinutes,
    String? model,
  }) {
    final appsText = topApps
        .take(5)
        .map((e) => '${appLabelForPrompt(e.key)} ${(e.value / 60000).round()}分钟')
        .join('、');
    final compare = diffFromYesterdayMinutes == null
        ? '无昨日数据可比'
        : (diffFromYesterdayMinutes >= 0
            ? '比昨天多 ${diffFromYesterdayMinutes} 分钟'
            : '比昨天少 ${-diffFromYesterdayMinutes} 分钟');

    final prompt = """
请根据以下今日手机使用数据，写一份简短分析。

- 今日手机总使用：$totalMinutes 分钟
- 其中标记为「有效」（学习/工作类）的时长：$effectiveMinutes 分钟
- 标记为「休闲」（娱乐/社交等非有效）的时长：$leisureMinutes 分钟
- 今日创建目标 $goalCount 个，完成 $completedCount 个
- 使用最多的应用：${appsText.isEmpty ? '无记录' : appsText}
- 与昨天对比：$compare

要求：
1. 先给一句话总结今天的状态（不要评分，不要套话）
2. 再列出 2 条具体发现，每条指向数据里的某个事实（哪个应用、哪个时段、时长多少）
3. 最后给 1 条今天就能执行的建议
4. 总字数不超过 160 字，不要用 Markdown 标题，不要分点编号用「· 」
""";

    return _streamChat(
      systemPrompt: _insightSystemPrompt,
      userPrompt: prompt,
      model: model,
    );
  }

  /// AI 助手多轮对话（流式）。
  ///
  /// 与洞察/复盘的区别：这里把**完整对话历史**发给模型，
  /// 所以它能接住「那微信呢？」这种指代上一轮的追问。
  /// 历史由调用方维护，本方法不落库。
  static Stream<String> streamChat({
    required List<ChatTurn> history,
    String? dataContext,
    String? model,
  }) {
    // 系统提示放最前，且不参与调用方的历史管理。
    // dataContext 是当天/近几天的使用数据摘要，模型只基于它回答。
    final systemContent = dataContext == null || dataContext.isEmpty
        ? _assistantSystemPrompt
        : '$_assistantSystemPrompt\n\n以下是当前的使用数据，回答时只能引用这些数字：\n$dataContext';
    // 防御性裁剪：空消息会让部分服务商直接 400；历史无限增长会撑爆上下文，
    // 最终表现为「聊到后面突然不能回复」。保留最近 20 轮足够接住追问。
    final cleanedHistory =
        history.where((m) => m.content.trim().isNotEmpty).toList();
    final recentHistory = cleanedHistory.length > 20
        ? cleanedHistory.sublist(cleanedHistory.length - 20)
        : cleanedHistory;
    final messages = <ChatTurn>[
      ChatTurn(role: 'system', content: systemContent),
      ...recentHistory,
    ];

    return _streamChatMessages(
      messages.map((m) => {'role': m.role, 'content': m.content}).toList(),
      model: model,
    );
  }

  /// 单轮问答的便捷封装：洞察、目标复盘都走这里。
  static Stream<String> _streamChat({
    required String systemPrompt,
    required String userPrompt,
    String? model,
  }) {
    return _streamChatMessages([
      {'role': 'system', 'content': systemPrompt},
      {'role': 'user', 'content': userPrompt},
    ], model: model);
  }

  static const Duration _connectTimeout = Duration(seconds: 30);
  static const Duration _streamTimeout = Duration(seconds: 75);

  /// 通用流式对话：负责通道选择、SSE 解析、错误翻译、非流式兜底。
  ///
  /// 关键行为：
  /// - SSE 正常有内容：逐段 yield；
  /// - SSE 返回 200 但一个内容块都没有：自动改非流式再请求一次；
  /// - SSE 5xx/网络断开且尚未输出任何内容：同样改非流式；
  /// - 已经输出过内容再失败：直接报错，避免重复拼接半段文本。
  static Stream<String> _streamChatMessages(
    List<Map<String, String>> messages, {
    String? model,
  }) async* {
    final config = await _resolveEndpoint(model: model);
    var emitted = false;
    var fallbackTried = false;

    try {
      await for (final chunk in _streamSse(config, messages)) {
        if (chunk.trim().isEmpty) continue;
        emitted = true;
        yield chunk;
      }

      if (!emitted) {
        // 有些网络/代理会返回 200，却把 SSE 缓冲到连接结束才一次性吐出，
        // 客户端可能一行内容都收不到。此时改用普通 JSON 请求，保证有回复。
        fallbackTried = true;
        yield await _complete(config, messages);
      }
    } on LlmException catch (e) {
      if (emitted || fallbackTried || !e.retryable) rethrow;
      fallbackTried = true;
      yield await _complete(config, messages);
    } catch (e) {
      if (emitted || fallbackTried) throw _friendlyNetworkError(e);
      fallbackTried = true;
      try {
        yield await _complete(config, messages);
      } catch (fallbackError) {
        if (fallbackError is LlmException) rethrow;
        throw _friendlyNetworkError(e);
      }
    }
  }

  static http.Request _buildRequest(
    ({
      String url,
      Map<String, String> headers,
      String model,
      String channel,
    }) config,
    List<Map<String, String>> messages, {
    required bool stream,
  }) {
    final request = http.Request('POST', Uri.parse(config.url));
    request.headers.addAll({
      ...config.headers,
      'Accept': stream ? 'text/event-stream' : 'application/json',
    });
    request.body = jsonEncode({
      'model': config.model,
      'stream': stream,
      'messages': messages,
    });
    return request;
  }

  /// SSE 通道。返回的流只包含实际文本增量。
  static Stream<String> _streamSse(
    ({
      String url,
      Map<String, String> headers,
      String model,
      String channel,
    }) config,
    List<Map<String, String>> messages,
  ) async* {
    final client = http.Client();
    try {
      final response = await client
          .send(_buildRequest(config, messages, stream: true))
          .timeout(_connectTimeout);

      if (response.statusCode != 200) {
        final body = await response.stream
            .bytesToString()
            .timeout(_connectTimeout);
        throw _statusError(response.statusCode, body, config.channel);
      }

      // 用 LineSplitter 做行切分：原来的 chunk.split('\n') 在网络分包时会
      // 把一条 SSE 消息切成两半，导致丢字或整段丢失。
      final lines = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(_streamTimeout);

      await for (final line in lines) {
        final content = parseSseContentLine(line);
        if (content != null) yield content;
      }
    } on LlmException {
      rethrow;
    } on TimeoutException {
      throw const LlmException(
        'AI 服务响应超时，请检查网络后重试。',
        retryable: true,
      );
    } catch (e) {
      throw LlmException(
        '网络连接失败，请检查网络后重试。($e)',
        retryable: true,
      );
    } finally {
      client.close();
    }
  }

  /// 非流式通道，作为 SSE 失败/空响应时的兜底。
  static Future<String> _complete(
    ({
      String url,
      Map<String, String> headers,
      String model,
      String channel,
    }) config,
    List<Map<String, String>> messages,
  ) async {
    final client = http.Client();
    try {
      final response = await client
          .send(_buildRequest(config, messages, stream: false))
          .timeout(_connectTimeout);
      final body = await response.stream.bytesToString().timeout(_streamTimeout);

      if (response.statusCode != 200) {
        throw _statusError(response.statusCode, body, config.channel);
      }

      final text = parseChatCompletionBody(body);
      if (text == null || text.trim().isEmpty) {
        throw const LlmException(
          'AI 服务返回了空内容，请重试或检查模型名称。',
        );
      }
      return text;
    } on LlmException {
      rethrow;
    } on TimeoutException {
      throw const LlmException(
        'AI 服务响应超时，请检查网络后重试。',
        retryable: true,
      );
    } catch (e) {
      throw LlmException(
        '网络连接失败，请检查网络后重试。($e)',
        retryable: true,
      );
    } finally {
      client.close();
    }
  }

  static LlmException _friendlyNetworkError(Object error) {
    if (error is TimeoutException) {
      return const LlmException(
        'AI 服务响应超时，请检查网络后重试。',
        retryable: true,
      );
    }
    return LlmException(
      '网络连接失败，请检查网络后重试。($error)',
      retryable: true,
    );
  }

  /// 把 HTTP 状态码翻译成人话，并保留状态码/是否可重试，
  /// 避免所有失败都被当成同一种「网络错误」。
  static LlmException _statusError(int code, String body, String channel) {
    final detail = _short(body);
    switch (code) {
      case 401:
      case 403:
        return LlmException(
          '鉴权失败（$code，通道：$channel）。请确认 API Key 与服务商匹配：'
          'DeepSeek Key 不能用于百炼，百炼 Key 也不能用于 DeepSeek。',
          statusCode: code,
        );
      case 400:
        return LlmException(
          'AI 服务拒绝了请求（400，通道：$channel）：$detail',
          statusCode: code,
        );
      case 402:
        return LlmException(
          '账户余额不足（402，通道：$channel）。',
          statusCode: code,
        );
      case 404:
        return LlmException(
          '接口地址不存在（404，通道：$channel）。请检查代理地址或服务商配置。',
          statusCode: code,
        );
      case 429:
        return LlmException(
          '请求太频繁或额度已用完（429，通道：$channel），稍后再试。',
          statusCode: code,
        );
      default:
        return LlmException(
          'AI 服务返回异常（$code，通道：$channel）：$detail',
          statusCode: code,
          retryable: code >= 500 || code == 408,
        );
    }
  }

  static const String _systemPrompt = '你是一个专注于学习效率分析的 AI 助手。用简洁、有温度的语言给出复盘。'
      '格式：先给一个评分（0-100分），再给一段 2-3 句话的分析，最后给一条具体可执行的建议。'
      '总字数不超过 150 字。';

  /// AI 助手对话的系统提示。
  /// dataSummary 由调用方按当天数据拼好传入——模型只能基于它回答，
  /// 避免编造不存在的应用或时段。
  static const String _assistantSystemPrompt =
      '你是「时光锚」App 内置的 AI 助手，帮助用户复盘自己的手机使用情况。'
      '回答必须只基于我提供的使用数据，数据里没有的应用、时段、数字一律不要编造；'
      '如果数据不足以回答，就直说「记录里没有这项数据」。'
      '语气自然简洁，像朋友帮你分析，不要说教，不要输出 Markdown 标题。';

  /// 今日洞察的系统提示。
  /// 明确禁止编造：用户数据里没有的时段、应用、数字一律不许出现。
  static const String _insightSystemPrompt = '你是一位观察用户手机使用习惯的助手。只依据我给出的数据说话，'
      '不要编造数据里没有的应用、时段或数字。'
      '语气克制、具体，像朋友在帮你复盘，不要空泛的鼓励，也不要说教。'
      '不要输出 Markdown 标题，不要用编号列表。';

  static String _short(String s) =>
      s.length <= 120 ? s : '${s.substring(0, 120)}…';
}

/// 发给模型前对应用名做一次脱敏。
///
/// 隐私政策写明「不会发送应用包名」，可记录里的 appName 在系统解析不到
/// 显示名时会退化成包名（usage_stats_service 里的 `?? packageName`，
/// 已卸载/被冻结的应用就走这条）。这里按「看起来像包名」兜住：含点、
/// 无空格、全小写 ASCII 的一律显示为「未知应用」——留着时长，去掉标识。
String appLabelForPrompt(String name) {
  final looksLikePackage = name.contains('.') &&
      !name.contains(' ') &&
      RegExp(r'^[a-z0-9_.]+$').hasMatch(name);
  return looksLikePackage ? '未知应用' : name;
}

/// 构建目标复盘的用户 prompt。
///
/// 抽成顶层纯函数：提示词是产品行为的一部分（比如点踩后的改写要求），
/// 只有能离线单测，改提示词才不会靠真机一遍遍试。
String buildGoalReviewPrompt({
  required String goalName,
  required int totalMinutes,
  required int effectiveMinutes,
  required int screenOffMinutes,
  required List<String> topDistractionApps,
  required List<String> topEffectiveApps,
  bool lastReviewDisliked = false,
}) {
  final phoneMinutes = totalMinutes - screenOffMinutes;
  final distractionText = topDistractionApps.isEmpty
      ? '无'
      : topDistractionApps.map(appLabelForPrompt).join('、');
  final effectiveText = topEffectiveApps.isEmpty
      ? '无'
      : topEffectiveApps.map(appLabelForPrompt).join('、');

  final dislikeNote = lastReviewDisliked
      ? '''

⚠️ 用户对上一次生成的复盘点了「没帮助」——上一次大概率太空泛。这一次必须：
1. 引用上面的具体数字（分心应用和时长、有效占比）指出最关键的一个问题；
2. 建议要具体到可执行的动作（什么时间、做什么），不要「保持专注」这类空话；
3. 不要重复上次的套话。'''
      : '';

  return '''
目标名称：$goalName
总时长：$totalMinutes 分钟
其中息屏时间：$screenOffMinutes 分钟（未使用手机）
手机使用时间：$phoneMinutes 分钟
有效时间：$effectiveMinutes 分钟
分心 App：$distractionText
有效 App：$effectiveText
请对这次目标完成情况进行简短复盘。$dislikeNote
''';
}

/// 解析非流式 OpenAI 兼容响应，返回 `choices[0].message.content`。
///
/// 返回 null 表示响应不是预期结构或正文为空；调用方应把它当成失败，
/// 不要静默当成「AI 没话说」。
String? parseChatCompletionBody(String body) {
  try {
    final json = jsonDecode(body) as Map<String, dynamic>;
    final choices = json['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final message = choices.first['message'] as Map<String, dynamic>?;
    final content = message?['content'] as String?;
    if (content == null || content.trim().isEmpty) return null;
    return content;
  } catch (_) {
    return null;
  }
}

/// 解析 SSE 的一行，返回这一行携带的增量文本；没有内容返回 null。
///
/// 抽成纯函数是为了能做单元测试：原来这段逻辑长在 `async*` 里，
/// 只能靠真机点一遍才知道有没有丢字。现在可以直接喂构造的行进来验证。
///
/// 约定：
/// - 只认 `data:` 开头的行，其余（`event:`/`id:`/空行）一律忽略
/// - `data: [DONE]` 是结束标记，返回 null
/// - 单行 JSON 解析失败不影响后续行（返回 null）
String? parseSseContentLine(String line) {
  if (!line.startsWith('data:')) return null;
  final data = line.substring(5).trim();
  if (data.isEmpty || data == '[DONE]') return null;
  try {
    final json = jsonDecode(data) as Map<String, dynamic>;
    final choices = json['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final delta = choices.first['delta'] as Map<String, dynamic>?;
    final content = delta?['content'] as String?;
    if (content != null && content.isNotEmpty) return content;
    return null;
  } catch (_) {
    // 单行解析失败不影响后续
    return null;
  }
}
