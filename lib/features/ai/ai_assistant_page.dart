import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../stats/stats_page.dart'
    show dailyAppUsageProvider, dailyUsageTotalProvider;
import '../../core/database/app_database.dart';
import '../../core/services/chat_history_store.dart';
import '../../core/services/llm_service.dart';
import '../../core/services/usage_sync_coordinator.dart';
import '../../core/utils/app_logger.dart';
import '../../core/widgets/app_gradient_button.dart';
import '../../core/widgets/page_header.dart';
import '../goals/widgets/permission_status_banner.dart';

enum _InsightPhase { loadingCache, idle, preparing, streaming, done, error }

/// 小智：今日洞察 + 多轮对话。
///
/// 今日洞察不再是统计页/聊天页上方一块独立的卡片，而是**聊天流里的第一条
/// 助手消息**：打开小智就能看到，生成后跟着对话一起滚动，追问时也不会被
/// 一块固定高度的卡片挤掉。统计页只保留数据图表。
class AiAssistantPage extends ConsumerStatefulWidget {
  const AiAssistantPage({super.key});

  @override
  ConsumerState<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends ConsumerState<AiAssistantPage>
    with WidgetsBindingObserver {
  final _messages = <ChatTurn>[];
  final _inputController = TextEditingController();
  final _scrollController = ScrollController();
  bool _sending = false;
  bool _contextReady = false;
  Future<void>? _contextFuture;
  ProviderSubscription<UsageSyncState>? _syncSub;

  /// 数据上下文准备失败：照常允许对话，但要在页面上说一声，
  /// 否则用户看到「基于你的真实使用数据回答」会以为出了 bug。
  bool _prepFailed = false;
  StreamSubscription<String>? _chatSub;
  String _dataContext = '';
  String? _error;

  // ===== 今日洞察状态 =====
  _InsightPhase _insightPhase = _InsightPhase.loadingCache;
  String _insightText = '';
  String? _insightError;
  StreamSubscription<String>? _insightSub;

  static const _insightPrefPrefix = 'ai_insight_';

  String get _todayInsightKey {
    final n = DateTime.now();
    return '$_insightPrefPrefix${n.year}-${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }

  String get _todayInsightTotalKey => '${_todayInsightKey}_total';

  // 常用提问，降低「不知道能问什么」的门槛
  static const _quickPrompts = [
    '帮我分析今天的手机使用情况',
    '我昨天和今天相比有什么变化？',
    '哪个应用最占用我的时间？',
    '给我一条现在就能做到的建议',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 小智在 IndexedStack 里，App 启动时就会 build，那时时间轴还没同步完，
    // 首次 _prepareContext 读到的很可能是空数据。同步成功后必须重读一次，
    // 否则会一直拿“0 分钟”回答，哪怕统计页已经显示真实时长。
    _syncSub = ref.listenManual<UsageSyncState>(
      usageSyncStateProvider,
      (previous, next) {
        if (next.phase == UsageSyncPhase.success &&
            previous?.phase != UsageSyncPhase.success) {
          // 同步刚改写了记录，最近 7 天的缓存必须失效后再准备上下文。
          // 只在这个时机做全量失效：回前台/发消息时数据没变，
          // 原来每次都 invalidate 14 个 provider，而统计页在 IndexedStack
          // 里 watch 着其中几个，跟着一起进 loading 闪屏。
          _invalidateRecentDataProviders();
          _prepareContext();
        }
      },
    );
    // ref.invalidate 需要 ProviderScope 完成挂载；放到首帧后再读，
    // 否则 Riverpod 会报“在 initState 完成前依赖 InheritedWidget”。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _prepareContext();
    });
    _loadInsightCache();
    _loadChatHistory();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncSub?.close();
    _chatSub?.cancel();
    _insightSub?.cancel();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 从时间轴/设置切回来时，数据可能刚补完，重新取一次上下文。
      _prepareContext();
    }
  }

  // ============================================================
  // 今日洞察
  // ============================================================

  Future<void> _loadInsightCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString(_todayInsightKey);
      final cachedTotal = prefs.getInt(_todayInsightTotalKey);
      // 旧缓存可能是在“还没同步到数据”时生成的 0 分钟洞察，
      // 不能继续当作今天的结论展示；直接回到可生成状态。
      final looksLikeZeroInsight = cached != null &&
          (cached.contains('今天共使用 0 分钟') ||
              cached.contains('总使用 0 分钟') ||
              cached.contains('今天总共用了0分钟') ||
              cached.contains('今天总共用了 0 分钟'));
      if (!mounted) return;
      setState(() {
        if (cached != null &&
            cached.trim().isNotEmpty &&
            !looksLikeZeroInsight &&
            (cachedTotal == null || cachedTotal > 0)) {
          _insightText = cached;
          _insightPhase = _InsightPhase.done;
        } else {
          _insightPhase = _InsightPhase.idle;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _insightPhase = _InsightPhase.idle);
    }
  }

  Future<void> _cacheInsight(String value, {int? totalMs}) async {
    if (value.trim().isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_todayInsightKey, value);
      if (totalMs != null) {
        await prefs.setInt(_todayInsightTotalKey, totalMs);
      }
    } catch (_) {
      // 缓存失败只影响下次进入是否需要重生成，不影响本次展示
    }
  }

  // ============================================================
  // 对话持久化
  // ============================================================

  /// 恢复上次对话（进程被系统回收后不再整段丢失）。
  /// 只在本轮还没有任何消息时应用：用户在加载完成前就发了消息的话，
  /// 不能拿磁盘上的旧状态覆盖它。
  Future<void> _loadChatHistory() async {
    final restored = await ChatHistoryStore.load();
    if (!mounted) return;
    if (_messages.isNotEmpty || restored.isEmpty) return;
    setState(() => _messages.addAll(restored));
  }

  /// 把当前对话写入磁盘。在每轮结束（而非流式过程中）调用，
  /// 避免每收一个 chunk 就写一次盘。
  Future<void> _persistChat() => ChatHistoryStore.save(_messages);

  /// 清空对话（历史与当前界面一起清，洞察消息不受影响）。
  Future<void> _confirmClearChat() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空对话'),
        content: const Text('将删除与小智的全部聊天记录，今日洞察不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ChatHistoryStore.clear();
    if (!mounted) return;
    setState(_messages.clear);
  }

  Future<void> _generateInsight() async {
    if (_insightPhase == _InsightPhase.preparing ||
        _insightPhase == _InsightPhase.streaming) {
      return;
    }
    await _insightSub?.cancel();

    setState(() {
      _insightPhase = _InsightPhase.preparing;
      _insightText = '';
      _insightError = null;
    });
    _scrollToBottom();

    final db = ref.read(databaseProvider);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    // 同理：用户可能刚同步完就点生成，不能拿旧的 0 分钟缓存。
    ref.invalidate(dailyAppUsageProvider(today));
    ref.invalidate(dailyUsageTotalProvider(today));
    ref.invalidate(dailyAppUsageProvider(yesterday));
    ref.invalidate(dailyUsageTotalProvider(yesterday));

    try {
      final stat = await db.getDailyStat(today);
      final appStats = await ref.read(dailyAppUsageProvider(today).future);
      final previousSystemTotal =
          await ref.read(dailyUsageTotalProvider(yesterday).future);
      final goals = await db.getAllGoals();

      // 与统计页「今日目标」同口径：按目标开始时间落在当天判定。
      // 原来按 createdAt 判定，昨天建、今天跑完的目标两边会对不上。
      final todayGoals = goals
          .where((g) =>
              !DateTime.fromMillisecondsSinceEpoch(g.startTime).isBefore(today))
          .toList();
      // 完成数同样对齐趋势统计口径：正常结束 + 用户自评完成
      final completed = todayGoals
          .where((g) => g.status == 'completed' && g.completed == true)
          .length;

      final topApps = appStats.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      final totalMs = appStats.values.fold<int>(0, (sum, value) => sum + value);
      final effectiveMs = stat?.effectiveTime ?? 0;
      final leisureMs = stat?.entertainTime ?? 0;
      final diff = previousSystemTotal <= 0
          ? null
          : ((totalMs - previousSystemTotal) / 60000).round();

      if (totalMs <= 0) {
        if (!mounted) return;
        setState(() {
          _insightPhase = _InsightPhase.error;
          _insightError = '今天还没有使用记录。到「时间轴」同步一次后，再生成今日洞察。';
        });
        return;
      }

      final ready = await LlmService.isReady();
      if (!ready) {
        final localText = _buildLocalInsight(
          totalMs: totalMs,
          effectiveMs: effectiveMs,
          leisureMs: leisureMs,
          topApps: topApps,
          diffMinutes: diff,
        );
        if (!mounted) return;
        setState(() {
          _insightText = localText;
          _insightPhase = _InsightPhase.done;
        });
        await _cacheInsight(localText, totalMs: totalMs);
        _scrollToBottom();
        return;
      }

      if (!mounted) return;
      setState(() => _insightPhase = _InsightPhase.streaming);

      _insightSub = LlmService.streamDailyInsight(
        totalMinutes: (totalMs / 60000).round(),
        effectiveMinutes: (effectiveMs / 60000).round(),
        leisureMinutes: (leisureMs / 60000).round(),
        topApps: topApps,
        goalCount: todayGoals.length,
        completedCount: completed,
        diffFromYesterdayMinutes: diff,
      ).listen(
        (chunk) {
          if (!mounted) return;
          setState(() => _insightText += chunk);
        },
        onDone: () async {
          if (!mounted) return;
          if (_insightText.trim().isEmpty) {
            setState(() {
              _insightPhase = _InsightPhase.error;
              _insightError = 'AI 服务没有返回内容，请重试；若持续失败请到设置检查 Key 与服务商。';
            });
            return;
          }
          setState(() => _insightPhase = _InsightPhase.done);
          await _cacheInsight(_insightText, totalMs: totalMs);
          _scrollToBottom();
        },
        onError: (e) {
          if (!mounted) return;
          setState(() {
            _insightText = '';
            _insightPhase = _InsightPhase.error;
            _insightError = e is LlmException ? e.message : '$e';
          });
        },
      );
    } catch (e, st) {
      AppLogger.error('AI insight generate failed', e, st, 'AiChat');
      if (!mounted) return;
      setState(() {
        _insightPhase = _InsightPhase.error;
        _insightError = '数据准备失败：$e';
      });
    }
  }

  String _buildLocalInsight({
    required int totalMs,
    required int effectiveMs,
    required int leisureMs,
    required List<MapEntry<String, int>> topApps,
    required int? diffMinutes,
  }) {
    final totalMin = (totalMs / 60000).round();
    final effectiveMin = (effectiveMs / 60000).round();
    final leisureMin = (leisureMs / 60000).round();
    final apps = topApps.take(3).map((entry) {
      return '${entry.key} ${(entry.value / 60000).round()} 分钟';
    }).join('、');
    final compare = diffMinutes == null
        ? ''
        : diffMinutes >= 0
            ? '，比昨天多 $diffMinutes 分钟'
            : '，比昨天少 ${-diffMinutes} 分钟';

    final suggestion = leisureMin > effectiveMin
        ? '休闲时间高于有效时间，下一次使用手机前先明确任务，并给娱乐应用设一个结束时间。'
        : '有效时间不低于休闲时间，可以继续保持；下一轮优先减少连续无目的切换。';

    return '本地分析（未配置外部 AI）\n'
        '今天共使用 $totalMin 分钟$compare，有效 $effectiveMin 分钟、'
        '休闲 $leisureMin 分钟。使用最多的是 ${apps.isEmpty ? '暂无应用记录' : apps}。\n'
        '$suggestion';
  }

  // ============================================================
  // 对话
  // ============================================================

  /// 重新组装给模型的使用数据摘要。
  ///
  /// 并发调用（同步成功、回到前台、发送消息前）只保留一次，
  /// 避免多个请求同时读库/写 setState。
  Future<void> _prepareContext() {
    final running = _contextFuture;
    if (running != null) return running;
    final future = _prepareContextInner();
    _contextFuture = future;
    future.whenComplete(() {
      if (identical(_contextFuture, future)) _contextFuture = null;
    });
    return future;
  }

  /// 使最近 7 天的使用数据缓存失效（只在时间轴同步成功后调用）
  void _invalidateRecentDataProviders() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (var i = 0; i < 7; i++) {
      final day = DateTime(today.year, today.month, today.day - i);
      ref.invalidate(dailyAppUsageProvider(day));
      ref.invalidate(dailyUsageTotalProvider(day));
    }
  }

  Future<void> _prepareContextInner() async {
    final db = ref.read(databaseProvider);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final weekAgo = today.subtract(const Duration(days: 6));

    try {
      final week = await db
          .getDailyStatsRange(weekAgo, today)
          .timeout(const Duration(seconds: 3));
      final todayStat =
          await db.getDailyStat(today).timeout(const Duration(seconds: 3));
      final appStats = await ref
          .read(dailyAppUsageProvider(today).future)
          .timeout(const Duration(seconds: 3));
      final todaySystemTotal = await ref
          .read(dailyUsageTotalProvider(today).future)
          .timeout(const Duration(seconds: 3));
      final topApps = appStats.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      final buf = StringBuffer();
      final totalMin = todaySystemTotal ~/ 60000;
      final effectiveMin = (todayStat?.effectiveTime ?? 0) ~/ 60000;
      final leisureMin = (todayStat?.entertainTime ?? 0) ~/ 60000;

      buf.writeln('【今日】总使用 $totalMin 分钟，有效 $effectiveMin 分钟，'
          '休闲 $leisureMin 分钟。');
      if (topApps.isNotEmpty) {
        buf.writeln('【今日应用 Top5】');
        for (final e in topApps.take(5)) {
          buf.writeln('- ${e.key}: ${(e.value / 60000).round()} 分钟');
        }
      }
      final statByDate = {
        for (final d in week)
          DateTime(d.date.year, d.date.month, d.date.day): d,
      };
      final weekDates = [
        for (var i = 0; i < 7; i++)
          DateTime(today.year, today.month, today.day - i),
      ];
      final weekTotals = await Future.wait([
        for (final day in weekDates)
          ref.read(dailyUsageTotalProvider(day).future),
      ]).timeout(const Duration(seconds: 6));
      if (weekTotals.any((total) => total > 0)) {
        buf.writeln('【最近 7 天，每天总使用（分钟）】');
        for (var i = 0; i < weekDates.length; i++) {
          final day = weekDates[i];
          final stat = statByDate[day];
          final label =
              '${day.month}/${day.day}: ${(weekTotals[i] / 60000).round()}分钟'
              '（有效 ${((stat?.effectiveTime ?? 0) / 60000).round()}）';
          buf.writeln('- $label');
        }
      }

      final hasAnyData = totalMin > 0 ||
          topApps.isNotEmpty ||
          weekTotals.any((total) => total > 0);

      if (!mounted) return;
      setState(() {
        _dataContext = hasAnyData ? buf.toString() : '';
        _contextReady = true;
        // 真的一条数据都没有时，不要让模型看到“总使用 0 分钟”，
        // 否则它会把 0 当成事实来回答；改成明确的“暂无数据”。
        _prepFailed = !hasAnyData;
      });
    } catch (e) {
      AppLogger.error(
          'AI context prepare failed', e, StackTrace.current, 'AiChat');
      if (!mounted) return;
      setState(() {
        _contextReady = true;
        _prepFailed = true;
      });
    }
  }

  Future<void> _send([String? preset]) async {
    final text = (preset ?? _inputController.text).trim();
    if (text.isEmpty || _sending) return;

    _inputController.clear();
    setState(() {
      _messages.add(ChatTurn(role: 'user', content: text));
      _error = null;
    });
    _scrollToBottom();
    // 用户消息先落盘：即使回复失败，下次恢复也能看到问过什么
    unawaited(_persistChat());

    // 每次发送前都重新读一次最新数据：用户可能刚同步完，
    // 而页面启动时准备好的上下文还是“0 分钟”。
    await _prepareContext();
    if (!mounted) return;

    final bool ready;
    try {
      ready = await LlmService.isReady().timeout(const Duration(seconds: 2));
    } catch (e, st) {
      AppLogger.error('Failed to read AI configuration', e, st, 'AiChat');
      if (!mounted) return;
      setState(() => _error = 'AI 配置读取失败，请重新进入应用后再试。');
      return;
    }
    if (!ready) {
      if (!mounted) return;
      setState(() {
        _messages.add(
          ChatTurn(role: 'assistant', content: _buildLocalReply(text)),
        );
      });
      unawaited(_persistChat());
      _scrollToBottom();
      return;
    }

    await _chatSub?.cancel();
    setState(() {
      _messages.add(const ChatTurn(role: 'assistant', content: ''));
      _sending = true;
    });

    try {
      _chatSub = LlmService.streamChat(
        history: _messages.sublist(0, _messages.length - 1),
        dataContext: _dataContext,
      ).listen(
        (chunk) {
          if (!mounted) return;
          setState(() {
            final last = _messages.last;
            _messages[_messages.length - 1] =
                ChatTurn(role: 'assistant', content: last.content + chunk);
          });
          _scrollToBottom();
        },
        onError: (e) {
          if (!mounted) return;
          setState(() {
            if (_messages.isNotEmpty && _messages.last.content.isEmpty) {
              _messages.removeLast();
            }
            _error = e is LlmException ? e.message : '$e';
            _sending = false;
          });
          unawaited(_persistChat());
        },
        onDone: () {
          if (!mounted) return;
          setState(() {
            if (_messages.isNotEmpty &&
                _messages.last.role == 'assistant' &&
                _messages.last.content.trim().isEmpty) {
              _messages.removeLast();
              _error = 'AI 服务没有返回内容，请重试；若持续失败请到设置检查 Key 与服务商。';
            }
            _sending = false;
          });
          unawaited(_persistChat());
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (_messages.isNotEmpty && _messages.last.content.isEmpty) {
          _messages.removeLast();
        }
        _error = '发送失败：$e';
        _sending = false;
      });
      unawaited(_persistChat());
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  String _buildLocalReply(String question) {
    if (_dataContext.trim().isEmpty) {
      return '【本地分析】\n暂时没有读到使用数据，请先到「时间轴」完成同步。'
          '配置外部 AI 后，还可以继续追问“哪个应用最占时间”等问题。';
    }
    return '【本地分析】\n$_dataContext\n'
        '你问的是“$question”。以上结论直接来自本地系统统计；'
        '配置「设置 → AI 复盘服务」后，可以进行更细致的多轮追问。';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppPageHeader(
            title: '小智',
            subtitle: '今日洞察 · 多维追问',
            actions: [
              IconButton(
                tooltip: '清空对话',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.delete_sweep_outlined, size: 20),
                onPressed: _confirmClearChat,
              ),
              const SizedBox(width: 4),
              const SyncStatusPill(compact: true),
            ],
          ),

          const PermissionStatusBanner(),

          // ===== 对话流：洞察是第一条助手消息 =====
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              itemCount: _messages.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return _InsightBubble(
                    phase: _insightPhase,
                    text: _insightText,
                    error: _insightError,
                    onGenerate: _generateInsight,
                  );
                }

                final m = _messages[index - 1];
                final isUser = m.role == 'user';
                if (!isUser && m.content.isEmpty && _sending) {
                  return const _TypingBubble();
                }
                return _bubble(theme, m.content, isUser);
              },
            ),
          ),

          // ===== 快捷提问：始终可用，不再只在“没有消息”时出现 =====
          // 40 而不是贴着 Chip 高度：主题化的 Chip 内边距变大，且系统
          // 字体放大时还会再长高，固定 36 会溢出画红条
          if (!_sending)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final p in _quickPrompts)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ActionChip(
                        label: Text(p, style: const TextStyle(fontSize: 12)),
                        onPressed: () => _send(p),
                      ),
                    ),
                ],
              ),
            ),

          if (_prepFailed)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: _NoticeBanner(
                icon: Icons.warning_amber_rounded,
                text: '暂时没读到完整的使用数据，回答可能不完整。到「时间轴」同步后会自动补上。',
                onDismiss: () => setState(() => _prepFailed = false),
              ),
            ),

          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: _NoticeBanner(
                icon: Icons.error_outline,
                text: _error!,
                isError: true,
                onDismiss: () => setState(() => _error = null),
              ),
            ),

          // ===== 输入框 =====
          Container(
            // 底部安全区/导航条空间已经由 MainShell 统一预留，
            // 这里不能再加一次 MediaQuery.padding.bottom：
            // 在底部手势区较高的机型上会把输入框顶到屏幕中间，
            // 下面留出一大块空白。
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface.withValues(alpha: 0.86),
              border: Border(
                top: BorderSide(
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputController,
                    enabled: !_sending,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    decoration: InputDecoration(
                      hintText: _contextReady ? '问问小智你的使用情况…' : '正在读取使用数据…',
                      hintStyle: theme.textTheme.bodyMedium?.copyWith(
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.55),
                        fontSize: 14,
                      ),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide.none,
                      ),
                      filled: true,
                      fillColor: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.6),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _sending
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : IconButton.filled(
                        onPressed: _send,
                        icon: const Icon(Icons.send_rounded, size: 18),
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(ThemeData theme, String text, bool isUser) {
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        decoration: BoxDecoration(
          color: isUser
              ? theme.colorScheme.primary
              : theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.75),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isUser ? 16 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 16),
          ),
        ),
        child: Text(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            height: 1.6,
            color: isUser
                ? Colors.white
                : theme.colorScheme.onSurface.withValues(alpha: 0.9),
          ),
        ),
      ),
    );
  }
}

/// 聊天流中的「今日洞察」消息。
class _InsightBubble extends StatelessWidget {
  const _InsightBubble({
    required this.phase,
    required this.text,
    required this.error,
    required this.onGenerate,
  });

  final _InsightPhase phase;
  final String text;
  final String? error;
  final Future<void> Function() onGenerate;

  bool get _busy =>
      phase == _InsightPhase.preparing || phase == _InsightPhase.streaming;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 15, 14, 15),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            primary.withValues(alpha: 0.14),
            primary.withValues(alpha: 0.045),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(18),
          topRight: Radius.circular(18),
          bottomLeft: Radius.circular(5),
          bottomRight: Radius.circular(18),
        ),
        border: Border.all(color: primary.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [primary, primary.withValues(alpha: 0.7)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.auto_awesome,
                    size: 17, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '小智 · 今日洞察',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '今天的使用数据 · 随时可以重新生成',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                ),
              ),
              if (phase == _InsightPhase.done)
                IconButton(
                  onPressed: _busy ? null : onGenerate,
                  tooltip: '重新生成',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.refresh_rounded, size: 18, color: primary),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (phase == _InsightPhase.loadingCache ||
              phase == _InsightPhase.preparing)
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child:
                      CircularProgressIndicator(strokeWidth: 2, color: primary),
                ),
                const SizedBox(width: 8),
                Text(
                  phase == _InsightPhase.preparing
                      ? '正在汇总今天的使用数据…'
                      : '正在读取今日洞察…',
                  style: theme.textTheme.bodySmall?.copyWith(color: primary),
                ),
              ],
            )
          else if (phase == _InsightPhase.error)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline,
                        size: 15, color: theme.colorScheme.error),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        error ?? '生成失败',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: onGenerate,
                  icon: const Icon(Icons.refresh, size: 15),
                  label: const Text('重试'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: primary,
                    side: BorderSide(color: primary.withValues(alpha: 0.4)),
                  ),
                ),
              ],
            )
          else if (phase == _InsightPhase.idle)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '把今天的使用时长、常用应用和昨日对比交给大模型，'
                  '生成一段具体到「哪个应用、哪个时段」的分析。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    height: 1.65,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: AppGradientButton(
                    onPressed: onGenerate,
                    height: 46,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.auto_awesome, size: 18, color: Colors.white),
                        SizedBox(width: 8),
                        Text(
                          '生成今日洞察',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            )
          else
            Text(
              text + (phase == _InsightPhase.streaming ? '▍' : ''),
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.72,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.9),
              ),
            ),
        ],
      ),
    );
  }
}

class _TypingBubble extends StatelessWidget {
  const _TypingBubble();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          color:
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.75),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(4),
            bottomRight: Radius.circular(16),
          ),
        ),
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: theme.colorScheme.primary,
          ),
        ),
      ),
    );
  }
}

/// 高对比度的提示胶囊条。
class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    required this.icon,
    required this.text,
    this.isError = false,
    this.onDismiss,
  });

  final IconData icon;
  final String text;
  final bool isError;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = isError
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onSurface;
    return Material(
      color: isError
          ? theme.colorScheme.errorContainer
          : theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: fg,
                  height: 1.45,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (onDismiss != null)
              SizedBox(
                width: 32,
                height: 24,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  iconSize: 16,
                  color: fg.withValues(alpha: 0.7),
                  icon: const Icon(Icons.close),
                  onPressed: onDismiss,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
