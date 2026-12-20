import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/database/app_database.dart';
import '../../../core/services/usage_stats_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_logger.dart';
import '../../../core/utils/time_formatter.dart';

/// 时间轴内容区的左起始偏移（px）。
/// 表头刻度和色块必须共用这一个值，否则两者会整体错位——
/// 之前表头带 +20，色块不带，20px 约等于 12 分钟，所有时间标注都是偏的。
const double _kTimelineLeftInset = 20;

/// 左侧「应用名 + 时长」列的固定宽度
const double _kLabelColumnWidth = 112;
const double _kRowHeight = 52;

class TimelineGantt extends ConsumerStatefulWidget {
  final List<AppUsageRecord> records;
  final DateTime date;
  final bool loadRecordLabels;
  final ValueChanged<TimelineSegment> onRecordTap;
  final ValueChanged<TimelineSegment>? onRecordLongPress;

  const TimelineGantt({
    super.key,
    required this.records,
    required this.date,
    required this.onRecordTap,
    this.loadRecordLabels = true,
    this.onRecordLongPress,
  });

  @override
  ConsumerState<TimelineGantt> createState() => _TimelineGanttState();
}

class _TimelineGanttState extends ConsumerState<TimelineGantt> {
  // 内容区水平滚动控制器（用户实际滑动的 controller）
  late final ScrollController _contentHorizontalController;
  // 表头时间刻度水平滚动控制器（被动跟随，不接受手势）
  late final ScrollController _headerHorizontalController;
  Map<int, Color> _recordLabelColors = const {};

  @override
  void initState() {
    super.initState();
    _contentHorizontalController = ScrollController();
    _headerHorizontalController = ScrollController();

    // 监听内容区水平滚动，被动同步表头位置
    _contentHorizontalController.addListener(() {
      if (!_contentHorizontalController.hasClients) return;
      final offset = _contentHorizontalController.offset;
      if (_headerHorizontalController.hasClients &&
          _headerHorizontalController.position.maxScrollExtent >= offset) {
        _headerHorizontalController.jumpTo(offset);
      }
    });
    if (widget.loadRecordLabels) {
      _loadRecordLabelColors();
    }
  }

  @override
  void didUpdateWidget(TimelineGantt oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 打标签不会改变 ID，新的查询结果仍需重读颜色。
    if (widget.loadRecordLabels &&
        (!oldWidget.loadRecordLabels ||
            !identical(oldWidget.records, widget.records))) {
      _loadRecordLabelColors();
    }
  }

  @override
  void dispose() {
    _contentHorizontalController.dispose();
    _headerHorizontalController.dispose();
    super.dispose();
  }

  Future<void> _loadRecordLabelColors() async {
    final records = widget.records;
    final db = ref.read(databaseProvider);
    final labels = await db.getAllLabels();
    final labelMap = {for (final label in labels) label.id: label};
    final mappings = await db
        .getAllLabelMappingsByRecordIds(records.map((r) => r.id).toList());
    final colors = <int, Color>{};
    for (final mapping in mappings) {
      final label = labelMap[mapping.labelId];
      if (label != null) {
        colors[mapping.recordId] = Color(label.color);
      }
    }
    if (mounted && identical(records, widget.records)) {
      setState(() => _recordLabelColors = colors);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final records = widget.records;
    final date = widget.date;

    // 根据记录计算实际的时间范围
    if (records.isEmpty) {
      return const Center(
        child: Text('暂无数据'),
      );
    }

    // 检测时间重叠（多个应用同时运行）
    bool hasOverlap = _detectTimeOverlap(records);

    // 先分组（会过滤掉当天累计不足 1 分钟的应用），
    // 再按「真正会画出来的记录」算时间窗。
    // 之前用全部记录算窗口：一条 10 秒的零碎记录就能把窗口往后撑半小时，
    // 结果右侧一大片空白，色块全挤在左边。
    final groupedRecords = _groupByApp(records);
    final drawable = groupedRecords.values.expand((l) => l).toList();
    if (drawable.isEmpty) {
      return const Center(child: Text('暂无数据'));
    }

    // 找出最早和最晚的时间
    int? minTime, maxTime;
    for (final r in drawable) {
      minTime ??= r.startTime;
      maxTime ??= r.endTime;
      if (r.startTime < minTime) minTime = r.startTime;
      if (r.endTime > maxTime) maxTime = r.endTime;
    }

    if (minTime == null || maxTime == null) {
      return const Center(child: Text('数据异常'));
    }

    // 当天边界（用于裁剪，不用于绘制范围）
    final dayStart = DateTime(date.year, date.month, date.day, 0, 0);
    final dayEnd = DateTime(date.year, date.month, date.day, 23, 59, 59, 999);

    // ── 自适应时间窗 ──
    // 原来固定画满 24 小时（24 × 100px = 2400px），而手机屏幕横向只能看到
    // 大约 2.5 小时——绝大多数人白天用手机，打开时间轴看到的就是一条条空轨道，
    // 色块全挤在最左边。这里改成只看「有数据的时段」：
    // 取最早一条的开始到最后一条的结束，前后各留 30 分钟，最短 2 小时。
    final rawStart = DateTime.fromMillisecondsSinceEpoch(minTime);
    final rawEnd = DateTime.fromMillisecondsSinceEpoch(maxTime);
    var winStart = rawStart.subtract(const Duration(minutes: 30));
    var winEnd = rawEnd.add(const Duration(minutes: 30));
    if (winStart.isBefore(dayStart)) winStart = dayStart;
    if (winEnd.isAfter(dayEnd)) winEnd = dayEnd;
    // 只有几分钟数据时不要把一小段拉伸到满屏，给个 2 小时的下限
    const minSpan = Duration(hours: 2);
    if (winEnd.difference(winStart) < minSpan) {
      final center = winStart.add(
        Duration(milliseconds: winEnd.difference(winStart).inMilliseconds ~/ 2),
      );
      winStart = center.subtract(const Duration(hours: 1));
      winEnd = center.add(const Duration(hours: 1));
      if (winStart.isBefore(dayStart)) {
        winStart = dayStart;
        winEnd = dayStart.add(minSpan);
      }
      if (winEnd.isAfter(dayEnd)) {
        winEnd = dayEnd;
        winStart = dayEnd.subtract(minSpan);
      }
    }

    final totalMs = winEnd.difference(winStart).inMilliseconds.toDouble();
    final rangeHours = totalMs / 3600000;

    // 每小时像素宽随窗口自适应，让整个窗口刚好铺满可视宽度。
    // 固定 100px/小时的前提是「窗口＝24 小时」，窗口收窄后必须跟着变，
    // 否则 2 小时的窗口只有 200px，挤在左边一条。
    final screenWidth = MediaQuery.sizeOf(context).width;
    final availableWidth =
        (screenWidth - _kLabelColumnWidth - 32).clamp(160.0, 2400.0);
    final pxPerHour = (availableWidth / rangeHours).clamp(40.0, 260.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DayOverviewCard(
          records: records,
          date: date,
          appCount: groupedRecords.length,
          hasOverlap: hasOverlap,
          rangeStart: winStart,
          rangeEnd: winEnd,
        ),
        // ✅ 时间轴表头（固定不垂直滚动，水平被动跟随内容区）
        Row(
          children: [
            // 左侧应用名列表头占位
            const SizedBox(width: _kLabelColumnWidth),
            // 右侧时间刻度：用独立 controller，由内容区滚动时 jumpTo 驱动
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                controller: _headerHorizontalController,
                physics: const NeverScrollableScrollPhysics(), // 不接受手势，只被动跟随
                padding: const EdgeInsets.only(right: 16),
                child: SizedBox(
                  width:
                      totalMs / 3600000 * pxPerHour + _kTimelineLeftInset + 40,
                  child: Column(
                    children: [
                      _TimeRuler(
                        rangeStart: winStart,
                        rangeEnd: winEnd,
                        totalMs: totalMs,
                        pxPerHour: pxPerHour,
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        // ✅ 主体区域：左侧固定名称 + 右侧甘特条，整体可垂直滚动
        // 内容区水平滚动时通过监听器同步带动表头
        Expanded(
          child: _SyncScrollGantt(
            groupedRecords: groupedRecords,
            dayStart: winStart,
            dayEnd: winEnd,
            totalMs: totalMs,
            pxPerHour: pxPerHour,
            onRecordTap: widget.onRecordTap,
            onRecordLongPress: widget.onRecordLongPress,
            theme: theme,
            horizontalScrollController: _contentHorizontalController,
            recordLabelColors: _recordLabelColors,
          ),
        ),
      ],
    );
  }

  bool _detectTimeOverlap(List<AppUsageRecord> records) {
    if (records.length <= 1) return false;
    final sorted = [...records]
      ..sort((a, b) => a.startTime.compareTo(b.startTime));
    for (int i = 0; i < sorted.length - 1; i++) {
      if (sorted[i].endTime > sorted[i + 1].startTime) return true;
    }
    return false;
  }

  Map<String, List<AppUsageRecord>> _groupByApp(List<AppUsageRecord> records) {
    final map = <String, List<AppUsageRecord>>{};
    for (final r in records) {
      map.putIfAbsent(r.appName, () => []).add(r);
    }
    // 不再隐藏不足 1 分钟的应用。系统统计与时间轴必须能互相对照，
    // 短应用也不能“统计里有、时间轴里消失”；可通过滚动查看。
    final sorted = map.entries.toList()
      ..sort((a, b) {
        final aDur = a.value.fold(0, (s, r) => s + r.duration);
        final bDur = b.value.fold(0, (s, r) => s + r.duration);
        return bDur.compareTo(aDur);
      });
    return Map.fromEntries(sorted);
  }
}

class _DayOverviewCard extends ConsumerWidget {
  const _DayOverviewCard({
    required this.records,
    required this.date,
    required this.appCount,
    required this.hasOverlap,
    required this.rangeStart,
    required this.rangeEnd,
  });

  final List<AppUsageRecord> records;
  final DateTime date;
  final int appCount;
  final bool hasOverlap;
  final DateTime rangeStart;
  final DateTime rangeEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // 与系统屏幕时间的口径差（桌面/系统界面/本应用/碎片），由最近一次
    // 重建时的原生核算产出。手动同步会覆盖最近 7 天，自动同步只覆盖
    // 今天，所以只有跑过重建的日期才有这行说明。
    final excluded = ref.watch(usageExcludedSummaryProvider)[
        DateTime(date.year, date.month, date.day)];
    // 和左侧每个 App 的时长、统计页的分布图共用同一份记录。
    // 不再用 queryUsageStats 的日累计值做“系统使用”，否则历史日期会显示
    // 今天早上的时长，和下面每行 App 的数字完全对不上。
    final totalMs =
        records.fold<int>(0, (sum, record) => sum + record.duration);
    final sorted = [...records]
      ..sort((a, b) => a.startTime.compareTo(b.startTime));
    final first = sorted.isEmpty
        ? null
        : DateTime.fromMillisecondsSinceEpoch(sorted.first.startTime);
    // 结束时间必须取所有记录 endTime 的最大值：按 startTime 排序后取
    // last.endTime，遇到「08:00–12:00 长会话 + 09:00–09:30 短会话」
    // 会显示 08:00–09:30，把真实最后使用时间提前了两个多小时。
    final lastEndMs = records.isEmpty
        ? null
        : records.map((r) => r.endTime).reduce((a, b) => a > b ? a : b);
    final last = lastEndMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(lastEndMs);
    // 跨天记录会被裁到 23:59:59.999，但旧数据可能正好落在次日 00:00。
    // 显示时归到当天 23:59，避免出现「00:00–00:00」这种看不懂的时段。
    final nextDayStart = DateTime(date.year, date.month, date.day + 1);
    final displayEnd = last != null && !last.isBefore(nextDayStart)
        ? DateTime(date.year, date.month, date.day, 23, 59)
        : last;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            theme.colorScheme.surface,
            theme.colorScheme.primary.withValues(alpha: 0.035),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
        boxShadow: AppTheme.shadowSm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '使用概览',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.center_focus_strong_rounded,
                      size: 12,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${_hhmm(rangeStart.millisecondsSinceEpoch)}'
                      '–${_hhmm(rangeEnd.millisecondsSinceEpoch)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _OverviewMetric(
                  label: '使用总时长',
                  value: totalMs.formatDurationShort(),
                  color: theme.colorScheme.primary,
                ),
              ),
              Container(
                width: 1,
                height: 30,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
              Expanded(
                child: _OverviewMetric(
                  label: '使用应用',
                  value: '$appCount 个',
                  color: AppTheme.secondaryColor,
                ),
              ),
              Container(
                width: 1,
                height: 30,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
              Expanded(
                child: _OverviewMetric(
                  label: '使用时段',
                  value: first == null || displayEnd == null
                      ? '--'
                      : '${first.hour.toString().padLeft(2, '0')}:'
                          '${first.minute.toString().padLeft(2, '0')}'
                          '–${displayEnd.hour.toString().padLeft(2, '0')}:'
                          '${displayEnd.minute.toString().padLeft(2, '0')}',
                  color: AppTheme.warningColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          if (excluded != null && excluded.totalMs > 0) ...[
            Text(
              '未计入系统屏幕时间：锁屏约 ${_minutesOf(excluded.lockscreenMs)} 分'
              ' · 桌面约 ${_minutesOf(excluded.launcherMs)} 分'
              ' · 系统界面约 ${_minutesOf(excluded.overlayMs)} 分'
              ' · 本应用约 ${_minutesOf(excluded.selfMs)} 分'
              ' · 微小碎片约 ${_minutesOf(excluded.fragmentMs)} 分',
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 9,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.38),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '本应用 ${totalMs.formatDurationShort()} + 以上 ≈ '
              '${(totalMs + excluded.totalMs).formatDurationShort()}'
              '（可与系统屏幕时间对照，为近似值）',
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 9,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.38),
              ),
            ),
          ] else
            Text(
              '按前台 App 事件还原 · 不含桌面 / 锁屏 / 本应用',
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 9,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.38),
              ),
            ),
          const SizedBox(height: 9),
          SizedBox(
            height: 30,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final dayStartMs = DateTime(date.year, date.month, date.day)
                    .millisecondsSinceEpoch;
                const dayMs = 24 * 60 * 60 * 1000;
                final now = DateTime.now();
                final isToday = now.year == date.year &&
                    now.month == date.month &&
                    now.day == date.day;
                final nowLeft =
                    ((now.millisecondsSinceEpoch - dayStartMs) / dayMs * width)
                        .clamp(0.0, width);
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                    for (final record in records)
                      if (record.endTime > record.startTime)
                        Positioned(
                          left:
                              ((record.startTime - dayStartMs) / dayMs * width)
                                  .clamp(0.0, width - 2),
                          width: ((record.endTime - record.startTime) /
                                  dayMs *
                                  width)
                              .clamp(2.0, width),
                          top: 5,
                          bottom: 5,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: _categoryColorOf(record.appCategory),
                              borderRadius: BorderRadius.circular(2.5),
                            ),
                          ),
                        ),
                    for (final hour in const [6, 12, 18])
                      Positioned(
                        left: hour / 24 * width,
                        top: 3,
                        bottom: 3,
                        width: 1,
                        child: ColoredBox(
                          color:
                              theme.colorScheme.surface.withValues(alpha: 0.8),
                        ),
                      ),
                    if (isToday)
                      Positioned(
                        left: nowLeft,
                        top: -2,
                        bottom: -2,
                        width: 1.5,
                        child: ColoredBox(color: theme.colorScheme.primary),
                      ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 5),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final hour in const ['00', '06', '12', '18', '24'])
                Text(
                  hour,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 9,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.38),
                  ),
                ),
            ],
          ),
          if (hasOverlap) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 13,
                  color: theme.colorScheme.secondary,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    '检测到重叠会话，总时长可能包含系统多窗口时间',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.secondary,
                      fontSize: 10,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _OverviewMetric extends StatelessWidget {
  const _OverviewMetric({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
            fontSize: 10,
          ),
        ),
      ],
    );
  }
}

/// ✅ 左右两列同步垂直滚动的甘特主体
/// 左列：应用名称（固定宽度96px，可垂直滚动）
/// 右列：时间段色块（可水平+垂直滚动，垂直与左列同步，水平与表头联动）
class _SyncScrollGantt extends StatefulWidget {
  final Map<String, List<AppUsageRecord>> groupedRecords;
  final DateTime dayStart;
  final DateTime dayEnd;
  final double totalMs;

  /// 每小时像素宽，由外层按可视宽度自适应算出
  final double pxPerHour;
  final ValueChanged<TimelineSegment> onRecordTap;
  final ValueChanged<TimelineSegment>? onRecordLongPress;
  final ThemeData theme;

  /// 与表头时间刻度共享的水平滚动控制器
  final ScrollController horizontalScrollController;
  final Map<int, Color> recordLabelColors;

  const _SyncScrollGantt({
    required this.groupedRecords,
    required this.dayStart,
    required this.dayEnd,
    required this.totalMs,
    required this.pxPerHour,
    required this.onRecordTap,
    this.onRecordLongPress,
    required this.theme,
    required this.horizontalScrollController,
    required this.recordLabelColors,
  });

  @override
  State<_SyncScrollGantt> createState() => _SyncScrollGanttState();
}

class _SyncScrollGanttState extends State<_SyncScrollGantt> {
  late final ScrollController _leftVertical;
  late final ScrollController _rightVertical;
  bool _isSyncing = false;

  @override
  void initState() {
    super.initState();
    _leftVertical = ScrollController();
    _rightVertical = ScrollController();

    // 左右垂直滚动互相同步
    _leftVertical.addListener(() {
      if (_isSyncing) return;
      _isSyncing = true;
      if (_rightVertical.hasClients) {
        _rightVertical.jumpTo(_leftVertical.offset);
      }
      _isSyncing = false;
    });
    _rightVertical.addListener(() {
      if (_isSyncing) return;
      _isSyncing = true;
      if (_leftVertical.hasClients) {
        _leftVertical.jumpTo(_rightVertical.offset);
      }
      _isSyncing = false;
    });

    // 初始定位到第一条数据附近，而不是时间轴开头。
    // 数据分散在全天时，甘特图是可横向滚动的；停在 00:00 的话，
    // 用户看到的前几行常常是空的，会误以为「没有记录」。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_contentHasClients) return;
      final earliest = _earliestRecordStartMs();
      if (earliest == null) return;
      final target = _kTimelineLeftInset +
          (earliest - widget.dayStart.millisecondsSinceEpoch) /
              3600000 *
              widget.pxPerHour -
          30;
      final c = widget.horizontalScrollController;
      final max = c.position.maxScrollExtent;
      c.jumpTo(target.clamp(0.0, max));
    });
  }

  bool get _contentHasClients => widget.horizontalScrollController.hasClients;

  int? _earliestRecordStartMs() {
    int? min;
    for (final list in widget.groupedRecords.values) {
      for (final r in list) {
        if (min == null || r.startTime < min) min = r.startTime;
      }
    }
    return min;
  }

  @override
  void dispose() {
    _leftVertical.dispose();
    _rightVertical.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.groupedRecords.entries.toList();

    return Row(
      children: [
        // 左侧：应用名称列（垂直滚动）
        Container(
          width: _kLabelColumnWidth,
          decoration: BoxDecoration(
            color: widget.theme.colorScheme.surface.withValues(alpha: 0.7),
            border: Border(
              right: BorderSide(
                color: widget.theme.colorScheme.outlineVariant
                    .withValues(alpha: 0.55),
              ),
            ),
          ),
          child: ListView.builder(
            controller: _leftVertical,
            physics: const ClampingScrollPhysics(),
            itemCount: entries.length + 1, // +1 for bottom padding
            itemBuilder: (context, index) {
              if (index == entries.length) {
                return const SizedBox(height: 40);
              }
              return _AppNameRow(
                appName: entries[index].key,
                records: entries[index].value,
                theme: widget.theme,
              );
            },
          ),
        ),
        // 右侧：可水平+垂直滚动的甘特条
        // ✅ 水平 ScrollController 与表头共享，滚动时表头同步跟随
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            controller: widget.horizontalScrollController,
            padding: const EdgeInsets.only(right: 16),
            child: SizedBox(
              width: widget.totalMs / 3600000 * widget.pxPerHour +
                  _kTimelineLeftInset +
                  40,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _TimelineGridPainter(
                        rangeStart: widget.dayStart,
                        rangeEnd: widget.dayEnd,
                        pxPerHour: widget.pxPerHour,
                        color: widget.theme.colorScheme.onSurface
                            .withValues(alpha: 0.035),
                      ),
                    ),
                  ),
                  ListView.builder(
                    controller: _rightVertical,
                    physics: const ClampingScrollPhysics(),
                    itemCount: entries.length + 1, // +1 for bottom padding
                    itemBuilder: (context, index) {
                      if (index == entries.length) {
                        return const SizedBox(height: 40);
                      }
                      return _GanttRow(
                        rowIndex: index,
                        appName: entries[index].key,
                        records: entries[index].value,
                        dayStart: widget.dayStart,
                        dayEnd: widget.dayEnd,
                        totalMs: widget.totalMs,
                        pxPerHour: widget.pxPerHour,
                        onTap: widget.onRecordTap,
                        onRecordLongPress: widget.onRecordLongPress,
                        theme: widget.theme,
                        recordLabelColors: widget.recordLabelColors,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TimelineGridPainter extends CustomPainter {
  const _TimelineGridPainter({
    required this.rangeStart,
    required this.rangeEnd,
    required this.pxPerHour,
    required this.color,
  });

  final DateTime rangeStart;
  final DateTime rangeEnd;
  final double pxPerHour;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rangeHours = rangeEnd.difference(rangeStart).inMinutes / 60;
    final stepHours = rangeHours <= 4 ? 0.5 : (rangeHours <= 8 ? 1.0 : 2.0);
    final stepMinutes = (stepHours * 60).round();
    var tick = DateTime(
      rangeStart.year,
      rangeStart.month,
      rangeStart.day,
      rangeStart.hour,
      rangeStart.minute ~/ stepMinutes * stepMinutes,
    );
    while (tick.isBefore(rangeStart)) {
      tick = tick.add(Duration(minutes: stepMinutes));
    }

    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    while (tick.isBefore(rangeEnd)) {
      final x = _kTimelineLeftInset +
          tick.difference(rangeStart).inMilliseconds / 3600000 * pxPerHour;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
      tick = tick.add(Duration(minutes: stepMinutes));
    }
  }

  @override
  bool shouldRepaint(covariant _TimelineGridPainter oldDelegate) {
    return oldDelegate.rangeStart != rangeStart ||
        oldDelegate.rangeEnd != rangeEnd ||
        oldDelegate.pxPerHour != pxPerHour ||
        oldDelegate.color != color;
  }
}

// 时间刻度尺
class _TimeRuler extends StatelessWidget {
  /// 可视区间的起止（不是当天 0 点，而是按数据自适应后的窗口）
  final DateTime rangeStart;
  final DateTime rangeEnd;
  final double totalMs;
  final double pxPerHour;

  const _TimeRuler({
    required this.rangeStart,
    required this.rangeEnd,
    required this.totalMs,
    required this.pxPerHour,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 选择合适的刻度间隔：范围≤4小时用30min，≤8小时用1h，否则用2h
    final rangeHours = rangeEnd.difference(rangeStart).inHours;
    final tickIntervalHours = rangeHours <= 4 ? 0.5 : (rangeHours <= 8 ? 1 : 2);
    final tickIntervalMs = tickIntervalHours * 3600000;

    return SizedBox(
      height: 24,
      width: totalMs / 3600000 * pxPerHour + _kTimelineLeftInset + 40,
      child: Stack(
        children: [
          // 生成刻度：从 dayStart 开始，每隔 tickInterval 加一个刻度
          ..._generateTicks(tickIntervalMs, theme),
        ],
      ),
    );
  }

  List<Positioned> _generateTicks(num tickIntervalMs, ThemeData theme) {
    final ticks = <Positioned>[];
    final stepMinutes = (tickIntervalMs / 60000).round();
    // 从整点/半点开始，而不是从“数据窗口的任意秒数”开始。
    // 旧实现可能生成 09:17、09:47 这种刻度，看起来像时间不准。
    var tickTime = DateTime(
      rangeStart.year,
      rangeStart.month,
      rangeStart.day,
      rangeStart.hour,
      rangeStart.minute ~/ stepMinutes * stepMinutes,
    );
    while (tickTime.isBefore(rangeStart)) {
      tickTime = tickTime.add(Duration(minutes: stepMinutes));
    }

    while (tickTime.isBefore(rangeEnd)) {
      final offsetMs =
          tickTime.difference(rangeStart).inMilliseconds.toDouble();
      // 与色块共用同一个左起始偏移
      final left = _kTimelineLeftInset + offsetMs / 3600000 * pxPerHour;

      // 时间标签：小时补零，这样刻度宽度一致、中心不会左右漂
      final label = tickTime.minute == 0
          ? '${tickTime.hour.toString().padLeft(2, '0')}:00'
          : '${tickTime.hour.toString().padLeft(2, '0')}:${tickTime.minute.toString().padLeft(2, '0')}';

      ticks.add(
        Positioned(
          // 用一个固定宽度的容器把文字居中压在刻度上，
          // 比原来写死 Transform.translate(-12) 更稳（不同字宽不会漂）
          left: left - 20,
          width: 40,
          top: 0,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 9,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
            ),
          ),
        ),
      );

      // 递增
      final nextMs = tickTime.millisecondsSinceEpoch + tickIntervalMs.toInt();
      tickTime = DateTime.fromMillisecondsSinceEpoch(nextMs);
    }

    return ticks;
  }
}

// 左侧固定的应用名行
class _AppNameRow extends StatelessWidget {
  final String appName;
  final List<AppUsageRecord> records;
  final ThemeData theme;

  const _AppNameRow({
    required this.appName,
    required this.records,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    final totalDuration =
        records.fold<int>(0, (sum, record) => sum + record.duration);

    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 8),
      child: SizedBox(
        height: _kRowHeight,
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: _categoryColorOf(records.first.appCategory),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    appName,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontSize: 11,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    totalDuration.formatDurationShort(),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 10,
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.42),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 单 App 甘特行
class _GanttRow extends ConsumerStatefulWidget {
  final int rowIndex;
  final String appName;
  final List<AppUsageRecord> records;
  final DateTime dayStart;
  final DateTime dayEnd;
  final double totalMs;
  final double pxPerHour;
  final ValueChanged<TimelineSegment> onTap;
  final ValueChanged<TimelineSegment>? onRecordLongPress;
  final ThemeData theme;
  final Map<int, Color> recordLabelColors;

  const _GanttRow({
    required this.rowIndex,
    required this.appName,
    required this.records,
    required this.dayStart,
    required this.dayEnd,
    required this.totalMs,
    required this.pxPerHour,
    required this.onTap,
    this.onRecordLongPress,
    required this.theme,
    required this.recordLabelColors,
  });

  @override
  ConsumerState<_GanttRow> createState() => _GanttRowState();
}

class _GanttRowState extends ConsumerState<_GanttRow> {
  @override
  Widget build(BuildContext context) {
    // 把同一 App 的相邻碎片合并成一段再画。
    //
    // 这是个关键改动：用户在一段时间里反复切进切出同一个 App，
    // 数据库里就是几十条几十秒的记录。逐条画出来是一排 3px 的竖线，
    // 「30 分钟抖音」看起来像 5 根细针——这就是之前"竖条不是人看的"的根源。
    // 合并后同一段连续使用就是一根完整的圆角条。
    final segments = _mergeForDisplay(widget.records);

    return Padding(
      padding: EdgeInsets.zero,
      child: SizedBox(
        height: _kRowHeight,
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.rowIndex.isEven
                      ? widget.theme.colorScheme.surface.withValues(alpha: 0.4)
                      : Colors.transparent,
                  border: Border(
                    bottom: BorderSide(
                      color: widget.theme.colorScheme.outlineVariant
                          .withValues(alpha: 0.34),
                    ),
                  ),
                ),
              ),
            ),
            // 各时间段色块
            ...segments.map((seg) {
              final dayStartMs = widget.dayStart.millisecondsSinceEpoch;
              final dayEndMs = widget.dayEnd.millisecondsSinceEpoch;

              // 先把记录裁到可视窗口内再算像素，否则跨窗口的记录会按全长画
              final visibleStart =
                  seg.start < dayStartMs ? dayStartMs : seg.start;
              final visibleEnd = seg.end > dayEndMs ? dayEndMs : seg.end;
              if (visibleEnd <= visibleStart) {
                return const SizedBox.shrink();
              }

              // 与表头刻度使用同一个左起始偏移，否则表头和色块整体错位
              final left = _kTimelineLeftInset +
                  (visibleStart - dayStartMs) / 3600000 * widget.pxPerHour;
              // 视觉宽度严格跟时长走：2–5 分钟就是一根细条，不再强行
              // 撑到 6px 看起来像「用了很久」。点击热区单独放大到 12px，
              // 避免细条点不中。
              final barWidth =
                  ((visibleEnd - visibleStart) / 3600000 * widget.pxPerHour)
                      .clamp(2.0, double.infinity);
              final hitWidth = barWidth < 12.0 ? 12.0 : barWidth;

              if (left.isNaN ||
                  barWidth.isNaN ||
                  left.isInfinite ||
                  barWidth.isInfinite) {
                AppLogger.warning(
                    'Segment ${seg.first.id}: Invalid calculations',
                    'TimelineGantt');
                return const SizedBox.shrink();
              }

              final labelColor = _getLabelColor(seg.first);
              final color =
                  labelColor ?? _colorForCategory(seg.first.appCategory);
              final minutes = (seg.duration / 60000).round();
              final spanMinutes = ((visibleEnd - visibleStart) / 60000).round();
              final spanMs = visibleEnd - visibleStart;
              final solidBlocks = [
                for (final (s, e)
                    in solidUsageRanges(seg, visibleStart, visibleEnd))
                  (
                    left: (s - visibleStart) / spanMs * barWidth,
                    width: ((e - s) / spanMs * barWidth)
                        .clamp(1.0, double.infinity),
                  ),
              ];

              return Positioned(
                left: left,
                top: 10,
                bottom: 10,
                width: hitWidth,
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => widget.onTap(seg),
                  onLongPress: widget.onRecordLongPress != null
                      ? () => widget.onRecordLongPress!(seg)
                      : null,
                  child: Tooltip(
                    message: '${seg.first.appName}\n'
                        '${_hhmm(visibleStart)} - ${_hhmm(visibleEnd)}\n'
                        '实际使用 $minutes 分钟 · 跨度 $spanMinutes 分钟'
                        '（${seg.records.length} 段记录）',
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: barWidth,
                        child: Stack(
                          children: [
                            // 底：连续使用窗口（首尾跨度，含合并进来的 ≤5 分钟
                            // 小间隙），半透明——它只表示「范围」，不是时长。
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(7),
                                  border: Border.all(
                                    color: color.withValues(alpha: 0.4),
                                  ),
                                ),
                              ),
                            ),
                            // 面：窗口内真实使用的时间段，实色、严格按原始
                            // 记录定位——条上的时长数字对应的就是这一层。
                            // 「宽度=跨度、文字=实际时长」的矛盾在这里收口。
                            Positioned.fill(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Stack(
                                  children: [
                                    for (final b in solidBlocks)
                                      Positioned(
                                        left: b.left,
                                        width: b.width,
                                        top: 0,
                                        bottom: 0,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              colors: [
                                                color,
                                                color.withValues(alpha: 0.78)
                                              ],
                                              begin: Alignment.topLeft,
                                              end: Alignment.bottomRight,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            if (barWidth >= 42)
                              Center(
                                child: Text(
                                  '$minutes 分',
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 9,
                                    fontWeight: FontWeight.w600,
                                    // 文字可能落在半透明间隙上，加投影保证可读
                                    shadows: [
                                      Shadow(
                                        blurRadius: 3,
                                        color:
                                            Colors.black.withValues(alpha: 0.5),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ],
        ),
      ),
    );
  }

  /// 同一 App 的相邻碎片合并成一段用于绘制（见 [mergeSegmentsForDisplay]）。
  List<TimelineSegment> _mergeForDisplay(
    List<AppUsageRecord> records,
  ) =>
      mergeSegmentsForDisplay(records);

  /// ✅ 获取 record 关联的标签颜色（有标签则返回标签颜色，否则返回null）
  Color? _getLabelColor(AppUsageRecord record) {
    return widget.recordLabelColors[record.id];
  }

  Color _colorForCategory(String category) => _categoryColorOf(category);
}

/// 应用分类 → 颜色。提为顶层函数，甘特行和顶部的全天分布条都要用。
Color _categoryColorOf(String category) {
  switch (category) {
    case 'game':
      return AppTheme.tagEntertain;
    case 'social':
      return AppTheme.tagSocial;
    case 'video':
      return AppTheme.accentColor;
    case 'productivity':
      return AppTheme.tagWork;
    case 'news':
      return AppTheme.tagStudy;
    default:
      return AppTheme.primaryColor.withValues(alpha: 0.6);
  }
}

/// 时间戳 → HH:MM
String _hhmm(int ms) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${dt.hour.toString().padLeft(2, '0')}:'
      '${dt.minute.toString().padLeft(2, '0')}';
}

/// 毫秒 → 取整分钟（口径说明用，向上取整避免「约 0 分」）
int _minutesOf(int ms) => (ms / 60000).ceil();

/// 时间轴上的一段「连续使用」。
///
/// [records] 保留所有原始记录 id，点击/打标签时必须对整段一起操作；
/// 只传 `first` 是旧实现的问题——长条打开后显示的是第一小段的 30 秒。
class TimelineSegment {
  const TimelineSegment({
    required this.start,
    required this.end,
    required this.records,
  });

  final int start;
  final int end;
  final List<AppUsageRecord> records;

  AppUsageRecord get first => records.first;

  /// 实际使用时长（各原始记录之和），不是「首尾跨度」。
  int get duration =>
      records.fold<int>(0, (sum, record) => sum + record.duration);
}

/// 同一 App 的相邻碎片合并成一段用于绘制。
///
/// Android 在视频播放、页面切换、聊天的 Activity 跳转时经常产生几十秒的
/// 碎片。5 分钟以内视为同一次连续使用；超过 5 分钟才断开，避免把「上午
/// 用一次、下午用一次」错误连成一条。
///
/// 合并结果携带全部原始记录，点击整段即可看到真实总时长、并批量打标签；
/// 甘特色块的画法见 [solidUsageRanges]——跨度是窗口，实际时长画成窗口内
/// 的实色块，两者不再互相矛盾。
List<TimelineSegment> mergeSegmentsForDisplay(
  List<AppUsageRecord> records, {
  int gapThresholdMs = 5 * 60 * 1000,
}) {
  final sorted = [...records]
    ..sort((a, b) => a.startTime.compareTo(b.startTime));
  final out = <TimelineSegment>[];

  for (final r in sorted) {
    if (r.startTime <= 0 || r.endTime <= r.startTime) continue;
    if (out.isNotEmpty && r.startTime - out.last.end <= gapThresholdMs) {
      final last = out.removeLast();
      out.add(TimelineSegment(
        start: last.start,
        end: r.endTime > last.end ? r.endTime : last.end,
        records: [...last.records, r],
      ));
    } else {
      out.add(TimelineSegment(
        start: r.startTime,
        end: r.endTime,
        records: [r],
      ));
    }
  }
  return out;
}

/// 合并段内「真实使用」的连续区间，用于甘特条上的实色块。
///
/// 合并段的首尾跨度包含合并进来的 ≤5 分钟小间隙，若整段画成实色，
/// 「宽度」与条上的实际时长文字就会对不上。这里把相接/重叠的原始记录
/// 并成块（零间隙合并），正值间隙不并入——半透明窗口底色如实透出。
///
/// 返回区间已裁剪到 [clipStartMs, clipEndMs] 并按时间升序。
/// 极短块在绘制层有 1px 下限（见调用处），保证可见。
List<(int, int)> solidUsageRanges(
  TimelineSegment seg,
  int clipStartMs,
  int clipEndMs,
) {
  final ranges = <(int, int)>[];
  for (final r in seg.records) {
    final s = r.startTime < clipStartMs ? clipStartMs : r.startTime;
    final e = r.endTime > clipEndMs ? clipEndMs : r.endTime;
    if (e <= s) continue;
    if (ranges.isNotEmpty && s <= ranges.last.$2) {
      final last = ranges.removeLast();
      ranges.add((last.$1, e > last.$2 ? e : last.$2));
    } else {
      ranges.add((s, e));
    }
  }
  return ranges;
}
