import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import 'dart:async';
import '../../core/database/app_database.dart';
import '../../core/services/maintenance_service.dart';
import '../../core/services/usage_stats_service.dart';
import '../../core/services/usage_sync_coordinator.dart';
import '../../core/utils/app_logger.dart';
import '../../core/utils/day_range.dart';
import '../stats/stats_page.dart';
import 'widgets/timeline_gantt.dart';
import 'widgets/date_selector.dart';
import '../goals/widgets/permission_status_banner.dart';
import '../../core/utils/time_formatter.dart';
import '../../core/widgets/page_header.dart';

// 当前选中日期 Provider
// 统一归一化到当天零点：这个值同时用作 dailyRecordsProvider 的缓存 key，
// 如果带时分秒，刷新时 invalidate 的是零点 key，两者不是同一个缓存实例，
// 结果就是「点刷新」和「30 秒自动同步」都不会更新列表。
final selectedDateProvider = StateProvider<DateTime>((ref) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
});

// 权限状态 Provider
final usagePermissionProvider = FutureProvider<bool>((ref) async {
  final service = ref.watch(usageStatsServiceProvider);
  return service.hasPermission();
});

// 标签筛选 Provider（null 表示显示全部）
final selectedFilterLabelProvider = StateProvider<int?>((ref) => null);

// 当日记录 Provider（支持标签过滤）
// ✅ 只展示 UsageStats 来源记录（goalId == null），目标监控记录在目标报告页独立展示
// 这样避免时间轴出现同一 App 同一时段两条重叠条目的问题
final dailyRecordsProvider =
    FutureProvider.family<List<AppUsageRecord>, DateTime>(
  (ref, date) async {
    final db = ref.watch(databaseProvider);
    final filterLabelId = ref.watch(selectedFilterLabelProvider);

    // 依赖权限状态。用户在系统设置里授权完回到 App 时，
    // 这个 provider 必须自动重算——否则它会一直用「授权前那次查询」
    // 缓存下来的空列表，表现就是「不重启 App 就看不到数据」。
    ref.watch(usagePermissionProvider);

    var records = await db.getUsageStatsRecordsByDate(date);

    // 如果选择了标签过滤，只返回包含该标签的记录
    if (filterLabelId != null) {
      // ✅ 一次性批量查询所有标签映射，避免N+1查询问题
      final allLabelMappings = await db.getAllLabelMappingsForDate(date);

      // 构建记录ID到标签ID列表的映射
      final labelIdsByRecord = <int, List<int>>{};
      for (final mapping in allLabelMappings) {
        labelIdsByRecord.putIfAbsent(mapping.recordId, () => []);
        labelIdsByRecord[mapping.recordId]!.add(mapping.labelId);
      }

      // 根据标签ID过滤记录
      final filteredRecords = records.where((record) {
        final labelIds = labelIdsByRecord[record.id] ?? [];
        return labelIds.contains(filterLabelId);
      }).toList();

      records = filteredRecords;
    }

    return records;
  },
);

class TimelinePage extends ConsumerStatefulWidget {
  const TimelinePage({super.key});

  @override
  ConsumerState<TimelinePage> createState() => _TimelinePageState();
}

class _TimelinePageState extends ConsumerState<TimelinePage>
    with WidgetsBindingObserver {
  Timer? _autoSyncTimer;
  ProviderSubscription<int>? _syncRequestSubscription;

  /// 最近一次 _rebuildDay 是否真的改写了数据库。
  /// 只有改写才 invalidate 列表，避免 30 秒一次的“同步中/重新加载”闪烁。
  bool _lastRebuildChanged = false;

  /// 同步串行队列的尾节点。
  ///
  /// 原实现用「时间戳 + 25 秒超时」模拟互斥：慢设备回填 7 天完全可能
  /// 超过 25 秒，超时后放行，两个 _rebuildDay 就会并发 clear/insert
  /// 同一天——正是这把锁要防的事故。改成 Future 队列：后到的请求排在
  /// 上一条之后串行执行，绝不并发；同时保留卡死自救——若前一条超过
  /// [_stuckSyncWatchdog] 仍没结束（平台通道丢失回调这类真实故障），
  /// 不再等它，宁可承担极小概率的并发，也不能让一次卡死把后续同步
  /// 永远堵死（那才是原来必须杀 App 重进的原因）。
  Future<void>? _syncQueueTail;

  static const _stuckSyncWatchdog = Duration(minutes: 3);

  /// 是否有同步任务在队列中（含正在执行的）。
  bool get _syncBusy => _syncQueueTail != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncRequestSubscription = ref.listenManual<int>(
      usageSyncRequestProvider,
      (previous, next) {
        AppLogger.debug('Immediate sync requested', 'Timeline');
        _syncThenBackfill();
      },
    );
    // 页面启动时同步今日数据
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppLogger.debug('initState: calling _syncTodayData', 'Timeline');
      // 必须串行：先重建今天，再补历史。
      // 原来两个调用并发，两个 _rebuildDay(today) 会同时 clear/insert，
      // 同一段会话可能被写两遍，或者一方刚写入又被另一方清掉。
      _syncThenBackfill();
      _startAutoSync();
    });
  }

  /// 串行执行「今天重建 → 最近 7 天回填」。
  /// 所有同步入口都经 [_enqueueSync] 排队，绝不并发清写。
  Future<void> _syncThenBackfill() {
    return _enqueueSync(() async {
      await _runTodaySync();
      if (!mounted) return;
      await _ensureHistoryBackfill();
    });
  }

  /// 把一个同步任务追加到串行队列尾部执行。
  ///
  /// 所有会 clear/insert 记录的入口（自动同步、回前台、手动同步、
  /// 授权后的历史回填）都必须走这里，否则两个 rebuild 并发操作同一天
  /// 会写出重复或半截的数据。
  Future<void> _enqueueSync(Future<void> Function() job) async {
    final completer = Completer<void>();
    final prev = _syncQueueTail;
    _syncQueueTail = completer.future;
    if (prev != null) {
      try {
        await prev.timeout(_stuckSyncWatchdog);
      } catch (_) {
        // 前一条超时/失败都不阻断本次
      }
    }
    // 等首帧维护（v2 去重）完成再动数据库，避免维护删重复记录、
    // 同步同时 clear/insert 今天，两个写流程交错。
    try {
      await MaintenanceService.ready.timeout(const Duration(seconds: 30));
    } catch (_) {
      // 维护异常/超时不能把时间轴卡死
    }
    try {
      await job();
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_syncQueueTail, completer.future)) _syncQueueTail = null;
    }
  }

  @override
  void dispose() {
    _autoSyncTimer?.cancel();
    _syncRequestSubscription?.close();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 前台自动同步：5 分钟一次，且静默执行。
  ///
  /// 原来是 30 秒一次，每次都会把列表置为 loading 并重写当天记录；
  /// 用户看到的就是时间轴每半分钟闪一下。使用记录不需要这么高的刷新频率，
  /// 手动刷新、回到前台、同步成功仍会立即更新。
  /// 五个主页面常驻 IndexedStack，切 Tab 不会触发 deactivate/activate
  /// （那对生命周期方法在旧版本里是死代码，已删）；
  /// 真正的暂停/恢复由下面的 AppLifecycleState 观察完成。
  void _startAutoSync() {
    _autoSyncTimer?.cancel();
    const interval = Duration(minutes: 5);
    _autoSyncTimer = Timer.periodic(interval, (_) {
      AppLogger.debug('Auto-sync triggered', 'Timeline');
      _syncTodayData(silent: true);
    });
    AppLogger.debug(
        'Auto-sync started (interval: ${interval.inMinutes}min)', 'Timeline');
  }

  // ✅ 应用生命周期管理
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      AppLogger.debug('App resumed - switching to foreground mode', 'Timeline');
      ref.invalidate(usagePermissionProvider);
      // 回到前台立刻补一次同步，而不是等下一个 5 分钟周期。
      // 串行：经队列排队执行，先今天，再最近 7 天。
      _syncThenBackfill();
      _startAutoSync();
    } else if (state == AppLifecycleState.paused) {
      // 退到后台就停掉定时器（省电）。注意：停的只是「实时刷新」，
      // 数据不会丢——重新回到前台时会按系统事件流整天的记录全量重建。
      // 目标监控走的是无障碍服务 + 原生直写 SQLite，完全不受这里影响。
      AppLogger.debug('App paused - stopping sync timer', 'Timeline');
      _autoSyncTimer?.cancel();
      AppLogger.debug('Auto-sync timer cancelled', 'Timeline');
    }
  }

  /// 同步今日数据入口（定时器/外部调用走这里，排队执行）
  ///
  /// 采用「全量重建」而不是「增量累加」：
  /// 系统给的是事件流，把当天所有 RESUMED→PAUSED 配成会话整体重写一遍，
  /// 是唯一能保证数字不重复计算的做法。原来的增量写法把
  /// totalTimeInForeground（当天累计值）当成区间增量去追加，同一天会被
  /// 叠成好几层，越同步数字越大。
  Future<void> _syncTodayData({bool silent = false}) {
    return _enqueueSync(() => _runTodaySync(silent: silent));
  }

  /// 今天重建的实际执行体，只在队列内被调用。
  Future<void> _runTodaySync({bool silent = false}) async {
    _lastRebuildChanged = false;
    if (!silent) {
      ref.read(usageSyncStateProvider.notifier).state =
          const UsageSyncState(phase: UsageSyncPhase.syncing);
    }
    try {
      final synced = await _syncTodayDataInner();
      if (!mounted) return;
      if (!silent) {
        ref.read(usageSyncStateProvider.notifier).state = UsageSyncState(
          phase: synced ? UsageSyncPhase.success : UsageSyncPhase.idle,
          lastSuccessAt: synced ? DateTime.now() : null,
          message: synced ? '今日使用记录已更新' : '等待使用情况权限',
        );
      }
    } catch (e, st) {
      // 同步失败也要留痕，不要静默吞掉
      AppLogger.error('Timeline sync failed', e, st, 'Timeline');
      if (mounted && !silent) {
        ref.read(usageSyncStateProvider.notifier).state = UsageSyncState(
          phase: UsageSyncPhase.error,
          message: '同步失败：${_firstLine(e)}',
        );
      }
    } finally {
      // 只有真的改写了记录才刷新列表。
      // 原实现无论数据变没变都会 invalidate，FutureProvider 进入 loading，
      // 时间轴每 30 秒整屏闪一次；这就是“一闪一闪”的来源。
      if (mounted && _lastRebuildChanged) {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        ref.invalidate(dailyRecordsProvider(today));
        ref.invalidate(dailyAppUsageProvider(today));
        ref.invalidate(dailyAppStatsProvider(today));
        ref.invalidate(dailyUsageTotalProvider(today));
      }
    }
  }

  Future<bool> _syncTodayDataInner() async {
    final service = ref.read(usageStatsServiceProvider);
    final hasPermission = await service.hasPermission();
    if (!hasPermission) {
      AppLogger.debug('No permission, returning', 'Timeline');
      return false;
    }
    ref.invalidate(usagePermissionProvider);

    final now = DateTime.now();
    await _rebuildDay(DateTime(now.year, now.month, now.day));
    return true;
  }

  /// 回填最近 N 天的使用记录。
  ///
  /// 授权之后只同步「今天」是不够的：用户刚装好 App 时当天可能只用了半小时，
  /// 时间轴和统计几乎是空的，看不出产品价值。系统的事件流其实保留着
  /// 更早的记录，所以这里一次性把前几天的补上。
  ///
  /// 每次启动都会**完整重建**这 7 天（先备份标签、再 clear/insert）：
  /// 旧版本可能已经把错误合并/丢弃后的数据写进库，增量跳过会让错误
  /// 一直留在库里。标签的保留由 _rebuildDay 的收集/恢复机制负责。
  ///
  /// 必须把失败数传出去：原来这里不管成败都返回 void，`_ensureHistoryBackfill`
  /// 会照样把每日标记写上，于是「某天因为系统限制没取到事件」之后，
  /// 今天这一整天都不会再尝试补——表现还是「重启后同步的只是当天」。
  Future<_BackfillResult> _backfillRecentDays({int days = 7}) async {
    final service = ref.read(usageStatsServiceProvider);
    if (!await service.hasPermission()) {
      return _BackfillResult(failedDays: days);
    }

    final now = DateTime.now();
    var detailedDays = 0;
    var summaryOnlyDays = 0;
    var emptyDays = 0;
    var failedDays = 0;

    for (var i = 0; i < days; i++) {
      final day = DateTime(now.year, now.month, now.day - i);
      try {
        // 每次完整重建 7 天，而不是“本地已有就跳过”。旧版本可能已经把
        // 错误合并/丢弃后的数据写进库；`_rebuildDay` 会先备份标签再重建。
        final result = await _rebuildDay(day);
        if (result.detailRecordCount > 0) {
          detailedDays++;
        } else if (result.systemAppCount > 0) {
          summaryOnlyDays++;
        } else {
          emptyDays++;
        }
      } catch (e, st) {
        // 单天失败不能中断整个回填，否则可能只补了今天就停
        failedDays++;
        AppLogger.error('Backfill failed for $day', e, st, 'Timeline');
      }
    }

    final result = _BackfillResult(
      detailedDays: detailedDays,
      summaryOnlyDays: summaryOnlyDays,
      emptyDays: emptyDays,
      failedDays: failedDays,
    );
    AppLogger.debug(
      'Backfill result: ${result.detailedDays} detailed, '
          '${result.summaryOnlyDays} summary-only, '
          '${result.emptyDays} empty, ${result.failedDays} failed',
      'Timeline',
    );
    // 即使只有系统汇总（没有逐次事件），统计页/时间轴概览也需要刷新；
    // 原来只在 detailedDays > 0 时 invalidate，summary-only 的日期会一直显示旧值。
    if (mounted && (detailedDays > 0 || summaryOnlyDays > 0)) {
      for (var i = 0; i < days; i++) {
        final day = DateTime(now.year, now.month, now.day - i);
        ref.invalidate(dailyRecordsProvider(day));
        ref.invalidate(dailyAppUsageProvider(day));
        ref.invalidate(dailyAppStatsProvider(day));
        ref.invalidate(dailyUsageTotalProvider(day));
      }
    }
    return result;
  }

  /// 手动触发「同步最近 7 天」，带进度提示。
  Future<void> _manualBackfill() async {
    final service = ref.read(usageStatsServiceProvider);
    if (!await service.hasPermission()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请先授予「使用情况访问」权限')),
        );
      }
      return;
    }
    if (!mounted) return;
    if (_syncBusy) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在同步，请稍候')),
      );
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(content: Text('正在同步最近 7 天的使用记录…')),
    );

    ref.read(usageSyncStateProvider.notifier).state =
        const UsageSyncState(phase: UsageSyncPhase.syncing);
    final now = DateTime.now();
    var backfill = const _BackfillResult();
    var syncedToday = false;
    await _enqueueSync(() async {
      try {
        backfill = await _backfillRecentDays(days: 7);
        // 已在串行队列内持有同步权，直接调用 Inner 不会再被并发挡回，
        // 也不会和队列里其他任务交错。
        syncedToday = await _syncTodayDataInner();
      } catch (e, st) {
        backfill = const _BackfillResult(failedDays: 7);
        AppLogger.error('Manual backfill failed', e, st, 'Timeline');
        if (mounted) {
          ref.read(usageSyncStateProvider.notifier).state = UsageSyncState(
            phase: UsageSyncPhase.error,
            message: '同步失败：${_firstLine(e)}',
          );
        }
      }
    });

    if (!mounted) return;
    if (syncedToday) {
      final syncedDays = backfill.detailedDays + backfill.summaryOnlyDays;
      ref.read(usageSyncStateProvider.notifier).state = UsageSyncState(
        phase: UsageSyncPhase.success,
        lastSuccessAt: DateTime.now(),
        backfilledDays: syncedDays,
        message: backfill.summaryOnlyDays == 0
            ? '最近 7 天已同步'
            : '已同步，${backfill.summaryOnlyDays} 天仅系统汇总',
      );
      // 手动同步会重建最近 7 天，不能只刷新今天；否则用户切到前几天的
      // 时间轴仍然看到旧列表。
      for (var i = 0; i < 7; i++) {
        final day = DateTime(now.year, now.month, now.day - i);
        ref.invalidate(dailyRecordsProvider(day));
        ref.invalidate(dailyAppUsageProvider(day));
        ref.invalidate(dailyAppStatsProvider(day));
        ref.invalidate(dailyUsageTotalProvider(day));
      }
    }
    messenger.hideCurrentSnackBar();
    final detail = backfill.summaryOnlyDays > 0
        ? '；${backfill.summaryOnlyDays} 天系统未提供详细时间轴'
        : '';
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          backfill.failedDays == 0
              ? '同步完成$detail'
              : '同步完成，${backfill.failedDays} 天读取失败$detail',
        ),
      ),
    );
  }

  /// 首次授权后自动补一次历史（每天最多一次）。
  ///
  /// 用户刚授权时，本地只有「今天」，时间轴和统计几乎是空的。
  /// 这里在后台把最近 7 天补上，让他一进来就能看到完整的趋势。
  /// 只在串行队列内被调用（_syncThenBackfill 的后半段）。
  Future<void> _ensureHistoryBackfill() async {
    final service = ref.read(usageStatsServiceProvider);
    if (!await service.hasPermission()) {
      return;
    }

    final now = DateTime.now();
    final key =
        'history_backfill_v2_${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    // 标记必须在**回填成功之后**才写。
    // 之前是先写标记再回填：回填中途 App 被杀（或一天失败），
    // 标记已经在了，之后永远不会再补——表现就是「重启后同步的还是当天」。
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(key) == true) {
        return;
      }
    } catch (_) {
      // 读不到标记就当作没补过，最多多跑一次
    }

    final backfill = await _backfillRecentDays(days: 7);

    // 只有「一天都没失败」才写标记。任何一天异常都不写，
    // 这样下次进页面/回前台会再补一次，直到补齐为止。
    if (backfill.failedDays == 0) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(key, true);
      } catch (_) {
        // 写标记失败只是会多跑一次，无伤大雅
      }
    } else {
      AppLogger.debug(
        'History backfill left ${backfill.failedDays} day(s) failed, will retry later',
        'Timeline',
      );
    }

    if (mounted) {
      final today = DateTime(now.year, now.month, now.day);
      ref.invalidate(dailyRecordsProvider(today));
    }
  }

  /// 重建某一天的 UsageStats 记录（先清后写）。
  Future<_DaySyncResult> _rebuildDay(DateTime day) async {
    final service = ref.read(usageStatsServiceProvider);
    final db = ref.read(databaseProvider);
    final now = DateTime.now();
    final dayStart = startOfDay(day);
    final dayEnd = startOfNextDay(day);
    // 今天只查到此刻；历史日期查整天。这里查询区间是左闭右开，
    // 与数据库侧 [dayStart, nextDayStart) 的口径保持一致。
    final to = dayEnd.isAfter(now) ? now : dayEnd;
    final existingRecords = await db.getUsageStatsRecordsByDate(dayStart);

    // Step 1: 从事件流还原这一天的全部前台会话。
    // 这份会话同时是时间轴、概览、统计页和 AI 上下文的唯一数据源，
    // 不再另外查 queryUsageStats 的日累计值（历史日期会串到今天）。
    // 排除明细（桌面/系统界面/本应用/碎片）用于概览卡的口径说明。

    final query =
        await service.queryUsageSessionsDetailed(from: dayStart, to: to);
    final sessions = query.sessions;
    if (mounted) {
      final normalizedDay = DateTime(dayStart.year, dayStart.month, dayStart.day);
      final summaryMap =
          Map<DateTime, UsageExcludedSummary>.from(
              ref.read(usageExcludedSummaryProvider));
      summaryMap[normalizedDay] = query.excluded;
      ref.read(usageExcludedSummaryProvider.notifier).state = summaryMap;
    }
    if (sessions.isEmpty) {
      // 没有事件不代表「当天没用过手机」：可能是系统没有保留逐次事件，
      // 或权限刚授予、事件尚未就绪。保留已有记录，避免把可用数据清空。
      AppLogger.debug(
          'No sessions for $dayStart, keep existing data', 'Timeline');
      return _DaySyncResult(
        detailRecordCount: existingRecords.length,
        systemAppCount: 0,
      );
    }

    // Step 2: 转换成待落库记录
    final newRecords = service.convertSessionsToRecords(sessions, dayStart);
    // 如果事件都小于 1 秒或被系统弹层过滤光，不能拿空列表去清空已有数据。
    // 此时系统汇总可能仍有值，页面应显示「有系统汇总、无详细时间轴」。
    if (newRecords.isEmpty) {
      AppLogger.debug(
        'No usable sessions for $dayStart (all filtered), keep existing data',
        'Timeline',
      );
      return _DaySyncResult(
        detailRecordCount: existingRecords.length,
        systemAppCount: 0,
      );
    }

    // Step 3: 数据没变化就直接跳过，避免每 30 秒重写整张表
    if (_sameAsExisting(existingRecords, newRecords)) {
      AppLogger.debug('Session set unchanged, skip rebuild', 'Timeline');
      return _DaySyncResult(
        detailRecordCount: existingRecords.length,
        systemAppCount: 0,
      );
    }

    // Step 3.5: 缩短守卫。事件流只增不减，健康重建的已完结会话总时长
    // 不可能变少；变少说明这次 ROM 返回的事件流被裁剪/节流（MIUI 常见）。
    // 拿残缺数据走下面的清库重写，就是把用户已同步到的时间整段抹掉——
    // 「同步之后刷新，时间就消失了」的根源。保留库内数据，等事件流恢复。
    // 判定基线是上次成功写入时间（daily_stats.updatedAt）。
    final lastSyncMs =
        (await db.getDailyStat(dayStart))?.updatedAt.millisecondsSinceEpoch ??
            0;
    if (wouldLoseUsageData(
      existingRecords,
      newRecords,
      lastSyncMs: lastSyncMs,
    )) {
      AppLogger.warning(
        'Rebuild for $dayStart would shrink usage data '
        '(${existingRecords.length} -> ${newRecords.length} records), '
        'ROM event stream likely trimmed; keep existing data',
        'Timeline',
      );
      return _DaySyncResult(
        detailRecordCount: existingRecords.length,
        systemAppCount: 0,
      );
    }

    // Step 4: 记录删除前先把标签映射按「包名 + 开始时间」存下来
    final labelMappings = await _collectLabelMappings(db, existingRecords);

    // Step 5-8: 清空重写 → 标签贴回 → 固化补挂 → 日统计，全部在一个事务里。
    //
    // 事务边界必须覆盖到标签归位为止：如果只包清库+插入，插入成功而标签
    // 恢复失败时，新记录已入库且无标签，下次重建收集到的映射就是空的——
    // 用户标签**永久丢失**。整体失败时回滚到「旧记录 + 旧标签 + 旧统计」
    // 的完整状态，下轮同步原样重来。
    await db.transaction(() async {
      await db.clearUsageStatsRecordsForDate(dayStart);
      await db.insertRecords(newRecords);

      if (labelMappings.isNotEmpty) {
        await _restoreLabelMappings(db, dayStart, labelMappings);
      }

      // 固化规则的承诺是「该包名下次将自动打上此标签」，重建后必须补挂一次，
      // 否则承诺落空。autoTagRecords 只作用于 UsageStats 轨道，
      // 不会污染目标监控记录。
      final autoTagged = await db.autoTagRecords(dayStart);
      if (autoTagged > 0) {
        AppLogger.debug('Auto-tagged $autoTagged records', 'Timeline');
      }

      // 日统计放在标签全部归位**之后**统一刷新。
      // 原来在 insert 后立刻刷，此时用户标签还没恢复回去，
      // effectiveTime/entertainTime 永远算成 0——统计页和时间轴对不上的
      // 又一个根源。
      await db.refreshDailyStat(dayStart);
    });
    _lastRebuildChanged = true;

    AppLogger.debug(
      'Rebuilt ${existingRecords.length} -> ${newRecords.length} records',
      'Timeline',
    );

    return _DaySyncResult(
      detailRecordCount: newRecords.length,
      systemAppCount: 0,
    );
  }

  /// 判断重建后的记录集与库中现有记录是否等价。
  /// 会话是确定性还原的，所以「条数 + 总时长 + 起止跨度」一致即视为没变。
  bool _sameAsExisting(
    List<AppUsageRecord> existing,
    List<AppUsageRecordsCompanion> incoming,
  ) {
    if (existing.length != incoming.length) return false;
    if (existing.isEmpty) return true;

    final oldRows = [
      for (final r in existing)
        '${r.packageName}|${r.startTime}|${r.endTime}|${r.duration}',
    ]..sort();
    final newRows = [
      for (final r in incoming)
        '${r.packageName.value}|${r.startTime.value}|'
            '${r.endTime.value}|${r.duration.value}',
    ]..sort();

    for (var i = 0; i < oldRows.length; i++) {
      if (oldRows[i] != newRows[i]) return false;
    }
    return true;
  }

  /// 收集现有记录上的标签映射（"packageName|startTime" -> labelIds）
  ///
  /// 键必须带 startTime：同一应用一天内可能有多条会话，用户完全可能
  /// 上午给某段打「学习」、晚上给另一段打「娱乐」。原来只按包名取并集，
  /// 重建后该包名的每条记录都被贴上同一个标签——用户的标注被静默改写。
  /// 会话还原是确定性的：同一事件流还原出的会话 startTime 不变，
  /// 「包名 + 开始时间」可以精确对号入座；对不上的（会话边界真的变了）
  /// 保持无标签，宁可让用户重打一次，也不能猜。
  Future<Map<String, List<int>>> _collectLabelMappings(
    AppDatabase db,
    List<AppUsageRecord> records,
  ) async {
    if (records.isEmpty) return {};
    // 一次批量查出所有映射，替代逐条 getLabelsByRecord 的 N+1 往返
    final allMappings =
        await db.getAllLabelMappingsByRecordIds(records.map((r) => r.id).toList());
    if (allMappings.isEmpty) return {};

    final keyOf = (AppUsageRecord r) => '${r.packageName}|${r.startTime}';
    final keyByRecordId = {for (final r in records) r.id: keyOf(r)};
    final mappings = <String, List<int>>{};
    for (final m in allMappings) {
      final key = keyByRecordId[m.recordId];
      if (key == null) continue;
      mappings.putIfAbsent(key, () => []).add(m.labelId);
    }
    return mappings;
  }

  /// Step 3: 将被删除记录的标签映射恢复到新记录上
  Future<void> _restoreLabelMappings(
    AppDatabase db,
    DateTime day,
    Map<String, List<int>> labelMappingsToRestore,
  ) async {
    AppLogger.debug(
        'Restoring ${labelMappingsToRestore.length} label mappings...',
        'Timeline');
    // 只用 UsageStats 来源的记录：getRecordsByDate 会把目标期间的监控记录
    // 也查出来，标签会顺手贴到那些记录上。
    final currentRecords = await db.getUsageStatsRecordsByDate(day);
    // 按标签分组后用 tagRecords 批量写入，替代逐条「1 删 + 1 插」的往返
    final recordIdsByLabel = <int, List<int>>{};
    for (final record in currentRecords) {
      final labelIds =
          labelMappingsToRestore['${record.packageName}|${record.startTime}'];
      if (labelIds == null || labelIds.isEmpty) continue;
      // 一条记录只保留一个标签（tagRecords 也是先删后插），
      // 所以只贴第一个。
      recordIdsByLabel.putIfAbsent(labelIds.first, () => []).add(record.id);
    }
    for (final entry in recordIdsByLabel.entries) {
      await db.tagRecords(recordIds: entry.value, labelId: entry.key);
    }
    AppLogger.debug('Label mappings restored', 'Timeline');
  }

  /// 错误提示只取第一行，避免把整个 PlatformException 堆栈塞进胶囊条。
  String _firstLine(Object error) {
    final text = error.toString().split('\n').first.trim();
    return text.length > 120 ? '${text.substring(0, 117)}…' : text;
  }

  @override
  Widget build(BuildContext context) {
    final rawDate = ref.watch(selectedDateProvider);
    // 再兜一层归一化：日期选择器/「回到今天」等入口可能塞进带时分秒的值，
    // 那样的 key 与 invalidate 用的零点 key 对不上，列表就不会刷新。
    final selectedDate = DateTime(rawDate.year, rawDate.month, rawDate.day);
    final recordsAsync = ref.watch(dailyRecordsProvider(selectedDate));
    final syncState = ref.watch(usageSyncStateProvider);
    final theme = Theme.of(context);

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppPageHeader(
            title: '时间轴',
            subtitle: DateFormat('MM月dd日 EEEE', 'zh_CN').format(selectedDate),
            actions: [
              const SyncStatusPill(compact: true),
              AppHeaderButton(
                icon: Icons.history_rounded,
                tooltip: '同步最近 7 天',
                onPressed: _syncBusy ? null : _manualBackfill,
              ),
              AppHeaderButton(
                icon: Icons.refresh_rounded,
                tooltip: '刷新今天',
                filled: true,
                onPressed: _syncBusy ? null : _syncTodayData,
              ),
            ],
          ),

          // 权限没开时一直挂一条可点击的提示。
          // 之前这个页面只在空状态里写一行灰字，没有任何「去授权」的入口，
          // 用户看到的是「时间轴什么都没有」，却不知道该点哪里。
          const PermissionStatusBanner(),

          // 同步失败不能只藏在页头的「同步失败」小胶囊里：用户需要知道
          // 是权限、平台通道还是系统没有返回事件，并能直接重试。
          if (syncState.phase == UsageSyncPhase.error)
            _SyncErrorBanner(
              message: syncState.message ?? '同步失败，请稍后重试',
              onRetry: _syncTodayData,
            ),

          const SizedBox(height: 12),

          // ===== 标签筛选 =====
          // 原来是一个占满整行的下拉框（灰底 + 大圆角），
          // 在没有筛选需求时它只是一块压在上面的灰色色块。
          // 改成一行横向滚动的 chip：高度只有原来的一半，
          // 而且「当前筛的是哪个标签」一眼可见，不用展开。
          _LabelFilterBar(),

          const SizedBox(height: 8),

          // ===== 日期选择器 =====
          DateSelector(
            selectedDate: selectedDate,
            onDateChanged: (date) {
              ref.read(selectedDateProvider.notifier).state = date;
            },
          ),

          const SizedBox(height: 8),

          // ===== 时间轴主体 =====
          Expanded(
            child: recordsAsync.when(
              // 刷新时保留上一帧数据，不要退回整屏 spinner。
              skipLoadingOnRefresh: true,
              data: (records) => records.isEmpty
                  ? _buildEmpty(context)
                  : TimelineGantt(
                      records: records,
                      date: selectedDate,
                      onRecordTap: (segment) =>
                          _showTagBottomSheet(context, segment),
                      onRecordLongPress: (segment) =>
                          _showRecordDetail(context, theme, segment),
                    ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('加载失败: $e')),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    return AppEmptyState(
      icon: Icons.timeline_rounded,
      title: '今天还没有使用记录',
      description: '授权「使用情况访问」后，回到这里会自动同步；'
          '也可以点下面的按钮，把最近 7 天的系统事件重新还原一次。',
      action: OutlinedButton.icon(
        onPressed: _syncBusy ? null : _manualBackfill,
        icon: const Icon(Icons.sync_rounded, size: 18),
        label: const Text('立即同步'),
      ),
    );
  }

  void _showRecordDetail(
      BuildContext context, ThemeData theme, TimelineSegment segment) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // 背景/圆角/拖动条由主题的 bottomSheetTheme 统一提供
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              segment.first.appName,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            _DetailRow(
              icon: Icons.access_time,
              label: '时长',
              value: segment.duration.formatDuration(),
              theme: theme,
            ),
            const SizedBox(height: 8),
            _DetailRow(
              icon: Icons.play_circle_outline,
              label: '开始时间',
              value: segment.start.formatTime(),
              theme: theme,
            ),
            const SizedBox(height: 8),
            _DetailRow(
              icon: Icons.stop_circle,
              label: '结束时间',
              value: segment.end.formatTime(),
              theme: theme,
            ),
            const SizedBox(height: 8),
            _DetailRow(
              icon: Icons.apps,
              label: '包名',
              value: segment.first.packageName,
              theme: theme,
            ),
            const SizedBox(height: 8),
            _DetailRow(
              icon: Icons.segment,
              label: '原始片段',
              value: '${segment.records.length} 段',
              theme: theme,
            ),
            const SizedBox(height: 16),
            // 编辑标签按钮
            FilledButton.tonal(
              onPressed: () {
                Navigator.pop(context);
                _showTagBottomSheet(context, segment);
              },
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.edit, size: 18),
                  SizedBox(width: 8),
                  Text('编辑标签'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showTagBottomSheet(BuildContext context, TimelineSegment segment) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // 不能写 Colors.transparent：弹层自身背景与顶部圆角都由主题的
      // bottomSheetTheme 提供，这里再置透明会让整块浮层变成透明板，
      // 底下的时间轴与底部导航直接透出来，文字互相压字。
      builder: (_) => TagBottomSheet(segment: segment),
    );
  }
}

// 打标签底部弹层（简化版，详细在 tags feature 中）
class TagBottomSheet extends ConsumerStatefulWidget {
  final TimelineSegment segment;
  const TagBottomSheet({super.key, required this.segment});

  @override
  ConsumerState<TagBottomSheet> createState() => _TagBottomSheetState();
}

class _TagBottomSheetState extends ConsumerState<TagBottomSheet> {
  bool _pinLabel = false; // 是否固化标签
  // 标签列表的 future 必须缓存在 State 里：写在 build 里的话，勾选/取消
  // 固化的每次 setState 都会产生新 Future，列表闪回加载圈并重查数据库。
  late final Future<List<UserLabel>> _labelsFuture =
      ref.read(databaseProvider).getAllLabels();

  @override
  void initState() {
    super.initState();
    _loadPinned();
  }

  /// 回显这个包名当前是否已固化：不读的话勾选框永远从「未勾」开始，
  /// 用户看不到自己之前设过什么，也没法判断该不该取消。
  Future<void> _loadPinned() async {
    final db = ref.read(databaseProvider);
    final pinnedId =
        await db.getPinnedLabelId(widget.segment.first.packageName);
    if (!mounted) return;
    setState(() => _pinLabel = pinnedId != null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final db = ref.watch(databaseProvider);

    // ✅ 修复 bottom overflowed：用 ConstrainedBox + SingleChildScrollView 限制最大高度
    final viewInsets = MediaQuery.of(context).viewInsets.bottom;
    final screenHeight = MediaQuery.of(context).size.height;

    // 背景/圆角/拖动条由主题的 bottomSheetTheme 统一提供
    return Container(
      // ✅ 限制最大高度为屏幕60%，避免标签过多时溢出
      constraints: BoxConstraints(
        maxHeight: screenHeight * 0.6,
      ),
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: viewInsets + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '为「${widget.segment.first.appName}」打标签',
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            Text(
              widget.segment.duration.formatDuration(),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
              ),
            ),
            Text(
              '${widget.segment.start.formatTime()} - ${widget.segment.end.formatTime()}'
              '（${widget.segment.records.length} 段记录）',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
              ),
            ),
            const SizedBox(height: 16),

            // 固化标签选项
            CheckboxListTile(
              title: const Text('📌 固化此标签'),
              subtitle: Text(
                '该包名下次将自动打上此标签',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
              value: _pinLabel,
              onChanged: (value) {
                setState(() {
                  _pinLabel = value ?? false;
                });
              },
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            const SizedBox(height: 12),

            // 标签列表
            FutureBuilder<List<UserLabel>>(
              future: _labelsFuture,
              builder: (context, snapshot) {
                if (!snapshot.hasData) return const CircularProgressIndicator();
                final labels = snapshot.data!;
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: labels
                      .map((label) => _LabelChip(
                            label: label,
                            onTap: () async {
                              // 整段一起打标签：合并段可能覆盖十几条原始记录，
                              // 只打第一条会导致「界面显示 1 小时、统计只算 30 秒」。
                              await db.tagRecords(
                                recordIds: widget.segment.records
                                    .map((record) => record.id)
                                    .toList(),
                                labelId: label.id,
                              );

                              // 固化关系：勾了就保存，取消勾选要能真正解绑，
                              // 否则用户没法撤销「下次自动打上」的承诺
                              if (_pinLabel) {
                                await db.pinLabel(
                                    widget.segment.first.packageName, label.id);
                              } else {
                                await db.unpinLabel(
                                    widget.segment.first.packageName);
                              }

                              // 用记录自己的日期，而不是「今天」。
                              // 查看历史日期时打标签，原来刷新的是今天的缓存，
                              // 结果色块不变、还顺手重算了今天的数据。
                              final recordDay = DateTime(
                                widget.segment.first.date.year,
                                widget.segment.first.date.month,
                                widget.segment.first.date.day,
                              );

                              // 立即重新计算统计（用于趋势图）
                              await db.refreshDailyStat(recordDay);

                              // ✅ 失效时间轴数据 Provider
                              ref.invalidate(dailyRecordsProvider(recordDay));
                              // ✅ 失效统计页饼图 Provider，确保标签分布立即更新
                              ref.invalidate(dailyAppStatsProvider(recordDay));

                              AppLogger.debug(
                                  'Label applied${_pinLabel ? ' and pinned' : ''} and UI refreshed',
                                  'Timeline');
                              if (context.mounted) Navigator.pop(context);
                            },
                          ))
                      .toList(),
                );
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

/// 详情行组件
class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final ThemeData theme;

  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon,
            size: 20,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
        const SizedBox(width: 12),
        Text(
          '$label：',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

class _LabelChip extends StatelessWidget {
  final UserLabel label;
  final VoidCallback onTap;
  const _LabelChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = Color(label.color);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label.emoji, style: const TextStyle(fontSize: 16)),
            const SizedBox(width: 6),
            Text(
              label.name,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 时间轴顶部的标签筛选条。
///
/// 用一行可横向滚动的 chip 代替原来的整行下拉框：
/// 高度从约 60 降到 34，不再是一块压住内容的灰色色块，
/// 而且当前筛选了哪个标签直接可见。
final _filterLabelsProvider =
    FutureProvider.autoDispose<List<UserLabel>>((ref) async {
  return ref.watch(databaseProvider).getAllLabels();
});

class _LabelFilterBar extends ConsumerWidget {
  const _LabelFilterBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final labelsAsync = ref.watch(_filterLabelsProvider);
    final selectedId = ref.watch(selectedFilterLabelProvider);
    final labels = labelsAsync.valueOrNull ?? const <UserLabel>[];

    // 选中的标签在设置页被删掉后，筛选条件会指向一个不存在的 id，
    // 列表就会永远是空的。这里自动回到「全部」。
    if (selectedId != null &&
        labels.isNotEmpty &&
        !labels.any((l) => l.id == selectedId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (ref.read(selectedFilterLabelProvider) == selectedId) {
          ref.read(selectedFilterLabelProvider.notifier).state = null;
        }
      });
    }

    // 没有标签时不占位（第一次使用的用户看不到这一行）
    if (labels.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        children: [
          _chip(
            context,
            label: '全部',
            color: theme.colorScheme.primary,
            selected: selectedId == null,
            onTap: () =>
                ref.read(selectedFilterLabelProvider.notifier).state = null,
          ),
          ...labels.map(
            (l) => Padding(
              padding: const EdgeInsets.only(left: 8),
              child: _chip(
                context,
                label: l.name,
                emoji: l.emoji,
                color: Color(l.color),
                selected: selectedId == l.id,
                // 再点一次已选中的标签＝取消筛选
                onTap: () => ref
                    .read(selectedFilterLabelProvider.notifier)
                    .state = selectedId == l.id ? null : l.id,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(
    BuildContext context, {
    required String label,
    String? emoji,
    required Color color,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? color.withValues(alpha: 0.16)
              : theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(17),
          border: Border.all(
            color:
                selected ? color.withValues(alpha: 0.55) : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (emoji != null) ...[
              Text(emoji, style: const TextStyle(fontSize: 13)),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                color: selected
                    ? color
                    : theme.colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 时间轴同步错误条：显示具体原因并提供重试。
class _SyncErrorBanner extends StatelessWidget {
  const _SyncErrorBanner({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: theme.colorScheme.error.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline,
              size: 18, color: theme.colorScheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
                height: 1.4,
              ),
            ),
          ),
          TextButton(
            onPressed: () => onRetry(),
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

class _DaySyncResult {
  const _DaySyncResult({
    required this.detailRecordCount,
    required this.systemAppCount,
  });

  final int detailRecordCount;
  final int systemAppCount;
}

class _BackfillResult {
  const _BackfillResult({
    this.detailedDays = 0,
    this.summaryOnlyDays = 0,
    this.emptyDays = 0,
    this.failedDays = 0,
  });

  final int detailedDays;
  final int summaryOnlyDays;
  final int emptyDays;
  final int failedDays;
}
