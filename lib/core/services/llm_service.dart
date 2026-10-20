import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// 大模型复盘服务。
///
/// 两条通道，优先走代理：
///
/// 1. **统一代理**（推荐，也是默认）：请求发到我们自己的一层转发服务，
///    由服务端持有百炼密钥。客户端不需要任何配置，装上就能用——
///    这对"评委会不会真的点开 AI 复盘"很关键。
///    代理地址通过编译期常量注入：`--dart-define=LLM_PROXY_URL=https://...`，
///    也可以在设置页临时覆盖（方便调试）。
///
/// 2. **直连百炼**（兜底）：用户自己填了 API Key 时生效，
///    相当于保留了一条不依赖我们服务器的通路。
///
/// 代理只做透传，返回的仍然是标准 OpenAI SSE 格式，所以下面的解析逻辑两条通道共用。
class LlmService {
  LlmService._();

  static const String _apiKeyPrefKey = 'bailian_api_key';
  static const String _proxyUrlPrefKey = 'llm_proxy_url';

  /// 直连百炼（OpenAI 兼容模式）
  static const String _directUrl =
      'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions';

  /// 编译期注入的代理地址；为空表示未部署代理。
  static const String _builtinProxyUrl = String.fromEnvironment(
    'LLM_PROXY_URL',
    defaultValue: '',
  );

  static const String _defaultModel = 'qwen-turbo';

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

  /// 当前是否可用：有代理，或用户自己配了 Key。
  static Future<bool> isReady() async {
    final proxy = await getProxyUrl();
    if (proxy.isNotEmpty) return true;
    final key = await getApiKey();
    return key != null && key.isNotEmpty;
  }

  // ─── 目标复盘 ───

  /// 生成目标 AI 复盘（流式），每次 emit 一段增量文本。
  static Stream<String> streamGoalReview({
    required String goalName,
    required int totalMinutes,
    required int effectiveMinutes,
    required int screenOffMinutes,
    required List<String> topDistractionApps,
    required List<String> topEffectiveApps,
    String model = _defaultModel,
  }) async* {
    final proxyUrl = await getProxyUrl();
    final apiKey = await getApiKey();

    final String endpoint;
    final Map<String, String> headers = {
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
    };

    if (proxyUrl.isNotEmpty) {
      endpoint = proxyUrl;
      headers['X-Client'] = 'timeanchor-android/1.0';
    } else if (apiKey != null && apiKey.isNotEmpty) {
      endpoint = _directUrl;
      headers['Authorization'] = 'Bearer $apiKey';
    } else {
      yield '未配置复盘服务，请到设置页填写服务地址或 API Key。';
      return;
    }

    final prompt = _buildPrompt(
      goalName: goalName,
      totalMinutes: totalMinutes,
      effectiveMinutes: effectiveMinutes,
      screenOffMinutes: screenOffMinutes,
      topDistractionApps: topDistractionApps,
      topEffectiveApps: topEffectiveApps,
    );

    final request = http.Request('POST', Uri.parse(endpoint));
    request.headers.addAll(headers);
    request.body = jsonEncode({
      'model': model,
      'stream': true,
      'messages': [
        {'role': 'system', 'content': _systemPrompt},
        {'role': 'user', 'content': prompt},
      ],
    });

    final client = http.Client();
    try {
      final streamedResponse = await client.send(request);

      if (streamedResponse.statusCode != 200) {
        final body = await streamedResponse.stream.bytesToString();
        yield '[请求失败 (${streamedResponse.statusCode}): ${_short(body)}]';
        return;
      }

      // 用 LineSplitter 做行切分：原来的 chunk.split('\n') 在网络分包时会
      // 把一条 SSE 消息切成两半，导致丢字或整段丢失。
      final lines = streamedResponse.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      await for (final line in lines) {
        if (!line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data.isEmpty || data == '[DONE]') continue;
        try {
          final json = jsonDecode(data) as Map<String, dynamic>;
          final choices = json['choices'] as List<dynamic>?;
          if (choices == null || choices.isEmpty) continue;
          final delta = choices.first['delta'] as Map<String, dynamic>?;
          final content = delta?['content'] as String?;
          if (content != null && content.isNotEmpty) {
            yield content;
          }
        } catch (_) {
          // 单行解析失败不影响后续
        }
      }
    } catch (e) {
      yield '[网络错误: $e]';
    } finally {
      client.close();
    }
  }

  static const String _systemPrompt =
      '你是一个专注于学习效率分析的 AI 助手。用简洁、有温度的语言给出复盘。'
      '格式：先给一个评分（0-100分），再给一段 2-3 句话的分析，最后给一条具体可执行的建议。'
      '总字数不超过 150 字。';

  static String _short(String s) =>
      s.length <= 120 ? s : '${s.substring(0, 120)}…';

  static String _buildPrompt({
    required String goalName,
    required int totalMinutes,
    required int effectiveMinutes,
    required int screenOffMinutes,
    required List<String> topDistractionApps,
    required List<String> topEffectiveApps,
  }) {
    final phoneMinutes = totalMinutes - screenOffMinutes;
    final distractionText =
        topDistractionApps.isEmpty ? '无' : topDistractionApps.join('、');
    final effectiveText =
        topEffectiveApps.isEmpty ? '无' : topEffectiveApps.join('、');

    return '''
目标名称：$goalName
总时长：$totalMinutes 分钟
其中息屏时间：$screenOffMinutes 分钟（未使用手机）
手机使用时间：$phoneMinutes 分钟
有效时间：$effectiveMinutes 分钟
分心 App：$distractionText
有效 App：$effectiveText
请对这次目标完成情况进行简短复盘。
''';
  }
}
