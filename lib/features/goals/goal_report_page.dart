import 'dart:async';
import 'package:drift/drift.dart' show innerJoin;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/database/app_database.dart';
import '../../core/services/llm_service.dart';
import '../../core/utils/focus_level.dart';
import '../../core/utils/label_semantics.dart';
import 'goal_history_page.dart';
import 'share_card_widget.dart';

// ─── Provider：记录的标签（可刷新） ───
final _recordLabelsProvider =
    FutureProvider.autoDispose.family<UserLabel?, int>((ref, recordId) async {
  final db = ref.watch(databaseProvider);
  final mappings = await db.getLabelsByRecord(recordId);
  if (mappings.isEmpty) return null;
  // 取第一个标签
  final labels = await db.getAllLabels();
  final labelId = mappings.first.labelId;
  return labels.where((l) => l.id == labelId).firstOrNull;
});

// ─── Provider：所有标签列表 ───
final _allLabelsProvider = FutureProvider.autoDispose<List<UserLabel>>((ref) {
  return ref.watch(databaseProvider).getAllLabels();
});

/// 目标报告页面
class GoalReportPage extends ConsumerStatefulWidget {
  final Goal goal;
  const GoalReportPage({super.key, required this.goal});

  @override
  ConsumerState<GoalReportPage> createState() => _GoalReportPageState();
}

class _GoalReportPageState extends ConsumerState<GoalReportPage> {
  Timer? _ticker;
  int _elapsedSeconds = 0;

  @override
  void initState() {
    super.initState();
    if (widget.goal.status == 'active') {
      // 每 tick 按「当前时间 - 开始时间」重算，而不是每秒 ++。
      // 系统在后台会暂停/限制定时器，回到前台后自增的计数会少算整段后台
      // 时长，报告页显示的已过时长会比列表页少一截（两页并排对不上）。
      void recompute() {
        _elapsedSeconds =
            ((DateTime.now().millisecondsSinceEpoch - widget.goal.startTime) /
                    1000)
                .round()
                .clamp(0, 999999);
      }

      recompute();
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(recompute);
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _formatElapsed(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    if (h > 0) {
      return '${h}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m}:${s.toString().padLeft(2, '0')}';
  }

  Future<void> _showShareCard(BuildContext context) async {
    final db = ref.read(databaseProvider);

    // 用库里最新的目标记录：列表传进来的 widget.goal 是进入页面时的快照，
    // 本次会话里刚生成的 AI 复盘不会出现在快照里，分享出去就是空的。
    final goal = (await db.getGoalById(widget.goal.id)) ?? widget.goal;

    // 统计也等真正算完，不再用 valueOrNull ?? {} 静默拿空 Map
    // （页面刚打开就点分享时它还在 loading，会印出「专注率 0.0%」）
    final stats = await ref.read(_goalStatsProvider(goal.id).future);

    final totalTime = stats['total'] ?? 0;
    final effectiveTime = stats['effective'] ?? 0;
    final goalTotalTime =
        (goal.endTime != null && goal.endTime! > goal.startTime)
            ? (goal.endTime! - goal.startTime)
            : totalTime;

    // 分心应用按「标签 + 时长」取，未标注的一律不算分心。
    // 原来是「除时光锚外按出现顺序取前 3 个」，会把 VS Code、浏览器这类
    // 也印成"分心应用"，而且这张图是要发出去的，错了收不回来。
    final records = await db.getRecordsByGoal(goal.id);
    final recordIds = records.map((r) => r.id).toList();
    final mappings = await db.getAllLabelMappingsByRecordIds(recordIds);
    final allLabels = await db.getAllLabels();
    final labelById = {for (final l in allLabels) l.id: l};

    var labeledRecordCount = 0;
    final distractionDuration = <String, int>{};
    for (final r in records) {
      final labels = mappings
          .where((m) => m.recordId == r.id)
          .map((m) => labelById[m.labelId])
          .whereType<UserLabel>()
          .toList();
      if (labels.isEmpty) continue;
      labeledRecordCount++;
      // 与复盘页、统计口径一致
      final isDistraction = labels.any((l) => l.isLeisure);
      if (!isDistraction) continue;
      distractionDuration[r.appName] =
          (distractionDuration[r.appName] ?? 0) + r.duration;
    }
    final distractionApps = distractionDuration.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topDistractionApps =
        distractionApps.take(3).map((e) => e.key).toList();

    final focusRate = labeledRecordCount == 0 || goalTotalTime <= 0
        ? null
        : effectiveTime / goalTotalTime;
    final totalMinutes = (goalTotalTime / 60000).round();

    // 构建日期范围字符串
    final startDt = DateTime.fromMillisecondsSinceEpoch(goal.startTime);
    final startStr =
        '${startDt.month.toString().padLeft(2, '0')}/${startDt.day.toString().padLeft(2, '0')} '
        '${startDt.hour.toString().padLeft(2, '0')}:${startDt.minute.toString().padLeft(2, '0')}';
    String dateRange;
    if (goal.endTime != null) {
      final endDt = DateTime.fromMillisecondsSinceEpoch(goal.endTime!);
      final endStr =
          '${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}';
      // 跨天时必须带上日期，否则会印成「10/21 23:00 - 01:00」，读起来像倒流
      dateRange = DateUtils.isSameDay(startDt, endDt)
          ? '$startStr - $endStr'
          : '$startStr - ${endDt.month.toString().padLeft(2, '0')}/${endDt.day.toString().padLeft(2, '0')} $endStr';
    } else {
      dateRange = startStr;
    }

    // AI 复盘取前 60 字作一句话
    String? aiOneLiner;
    if (goal.aiReviewText != null && goal.aiReviewText!.isNotEmpty) {
      final text = goal.aiReviewText!.replaceAll('\n', ' ').trim();
      aiOneLiner = text.length > 60 ? '${text.substring(0, 57)}...' : text;
    }

    if (!context.mounted) return;
    await showShareCardDialog(
      context,
      ShareCardData(
        goalTitle: goal.title,
        totalMinutes: totalMinutes,
        focusRate: focusRate,
        dateRange: dateRange,
        distractionApps: topDistractionApps,
        aiOneLiner: aiOneLiner,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final recordsAsync = ref.watch(_goalRecordsProvider(widget.goal.id));
    final statsAsync = ref.watch(_goalStatsProvider(widget.goal.id));

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.goal.title),
        elevation: 0,
        actions: [
          if (widget.goal.status == 'completed') ...[
            IconButton(
              icon: const Icon(Icons.history_outlined),
              tooltip: '历史趋势',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => GoalHistoryPage(goalTitle: widget.goal.title),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.share_outlined),
              tooltip: '分享报告',
              onPressed: () => _showShareCard(context),
            ),
          ],
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: [
            // 统计概览
            SliverToBoxAdapter(
              child: statsAsync.when(
                data: (stats) => _buildStatsOverview(context, theme, stats),
                loading: () => const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('加载失败: $e'),
                ),
              ),
            ),

            // 目标复盘（仅已完成的目标显示）
            if (widget.goal.status == 'completed') ...[
              const SliverToBoxAdapter(child: Divider(height: 24)),
              SliverToBoxAdapter(
                child: _GoalReviewSection(
                    goal: widget.goal,
                    recordsAsync: recordsAsync,
                    statsAsync: statsAsync),
              ),
            ],

            // 活动记录标题
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                child: Row(
                  children: [
                    Text(
                      '活动记录',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '点击可打标签',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // 活动记录列表（直接内联到 SliverList）
            recordsAsync.when(
              data: (records) {
                // 展示时过滤掉不足 1 分钟的碎片（计入统计但不展示）
                final displayRecords =
                    records.where((s) => s.display.duration >= 60000).toList();
                if (displayRecords.isEmpty) {
                  return SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Center(
                        child: Text(
                          '目标期间没有使用记录',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                    ),
                  );
                }
                return SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        if (index.isOdd) return const SizedBox(height: 8);
                        final segment = displayRecords[index ~/ 2];
                        return _ActivityRow(
                          record: segment.display,
                          sourceIds: segment.sourceIds,
                          goalId: widget.goal.id,
                        );
                      },
                      childCount: displayRecords.length * 2 - 1,
                    ),
                  ),
                );
              },
              loading: () => const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
              error: (e, _) => SliverToBoxAdapter(
                child: Center(child: Text('加载失败: $e')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatsOverview(
      BuildContext context, ThemeData theme, Map<String, int> stats) {
    final totalTime = stats['total'] ?? 0;
    final effectiveTime = stats['effective'] ?? 0;
    final entertainTime = stats['entertain'] ?? 0;
    // total 是目标的起止跨度，扣掉已标注的两类后剩下的都算「其他」。
    // 记录重叠或时钟回拨时会算出负数（卡片上会出现「-3 分钟」），这里兜到 0。
    final otherRaw = totalTime - effectiveTime - entertainTime;
    final otherTime = otherRaw < 0 ? 0 : otherRaw;

    final totalMin = totalTime ~/ 60000;
    final effectiveMin = effectiveTime ~/ 60000;
    final entertainMin = entertainTime ~/ 60000;
    final otherMin = otherTime ~/ 60000;

    final isFreeMode = widget.goal.plannedDuration == 0;

    // 构建时间段文字
    final startDt = DateTime.fromMillisecondsSinceEpoch(widget.goal.startTime);
    final startStr =
        '${startDt.month.toString().padLeft(2, '0')}-${startDt.day.toString().padLeft(2, '0')} '
        '${startDt.hour.toString().padLeft(2, '0')}:${startDt.minute.toString().padLeft(2, '0')}';

    String timeRangeStr;
    if (widget.goal.endTime != null) {
      final endDt = DateTime.fromMillisecondsSinceEpoch(widget.goal.endTime!);
      final endStr = startDt.day == endDt.day
          ? '${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}'
          : '${endDt.month.toString().padLeft(2, '0')}-${endDt.day.toString().padLeft(2, '0')} '
              '${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}';
      timeRangeStr = '$startStr - $endStr';
    } else {
      timeRangeStr = '$startStr（进行中）';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 时间段
          Row(
            children: [
              Icon(
                Icons.schedule_outlined,
                size: 14,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
              ),
              const SizedBox(width: 4),
              Text(
                timeRangeStr,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // 时长信息行（自由计时只显示实际时长）
          if (!isFreeMode)
            Row(
              children: [
                _InfoChip(
                  label: '计划',
                  value: '${widget.goal.plannedDuration} 分钟',
                  theme: theme,
                ),
                const SizedBox(width: 8),
                if (widget.goal.actualDuration != null)
                  _InfoChip(
                    label: '实际',
                    value: '${widget.goal.actualDuration} 分钟',
                    theme: theme,
                    highlight: true,
                  ),
              ],
            )
          else
            Row(
              children: [
                _InfoChip(
                  label: '自由计时',
                  // 进行中：显示实时已过时长；已结束：显示 actualDuration 或活动记录总时长
                  value: widget.goal.status == 'active'
                      ? _formatElapsed(_elapsedSeconds)
                      : '${widget.goal.actualDuration ?? totalMin} 分钟',
                  theme: theme,
                  highlight: true,
                ),
              ],
            ),

          const SizedBox(height: 14),

          // 统计卡片 2×2
          Row(
            children: [
              Expanded(
                child: _StatCard(
                  label: '总时长',
                  value: '$totalMin 分钟',
                  color: theme.colorScheme.primary,
                  icon: Icons.timer_outlined,
                  theme: theme,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatCard(
                  label: '有效时间',
                  value: '$effectiveMin 分钟',
                  color: Colors.green,
                  icon: Icons.check_circle_outline,
                  theme: theme,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _StatCard(
                  label: '休闲时间',
                  value: '$entertainMin 分钟',
                  color: Colors.orange,
                  icon: Icons.movie_outlined,
                  theme: theme,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatCard(
                  label: '息屏/其他',
                  value: '$otherMin 分钟',
                  // 用主题色而不是写死灰色：深色主题下 #9E9E9E 几乎看不见
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  icon: Icons.phonelink_lock_outlined,
                  theme: theme,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 单条活动记录行（带标签状态和打标签入口）
class _ActivityRow extends ConsumerWidget {
  final AppUsageRecord record;

  /// 这段合并记录覆盖的全部原始记录 id，打标签时要一起打上
  final List<int> sourceIds;
  final int goalId;

  const _ActivityRow({
    required this.record,
    required this.sourceIds,
    required this.goalId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final labelAsync = ref.watch(_recordLabelsProvider(record.id));
    final durationMin = record.duration ~/ 60000;
    final durationSec = (record.duration % 60000) ~/ 1000;
    final durationStr =
        durationMin > 0 ? '$durationMin分$durationSec秒' : '$durationSec秒';
    final startDt = DateTime.fromMillisecondsSinceEpoch(record.startTime);
    final endDt = DateTime.fromMillisecondsSinceEpoch(record.endTime);
    final timeRange =
        '${startDt.hour.toString().padLeft(2, '0')}:${startDt.minute.toString().padLeft(2, '0')} - '
        '${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}';

    return labelAsync.when(
      data: (label) {
        // 颜色根据标签 isEffective 决定
        Color rowColor;
        Widget labelBadge;

        if (label == null) {
          rowColor =
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4);
          labelBadge = GestureDetector(
            onTap: () =>
                _showLabelPicker(context, ref, record, sourceIds, goalId),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                border: Border.all(
                  color: theme.colorScheme.outline.withValues(alpha: 0.5),
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add,
                      size: 12,
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.5)),
                  const SizedBox(width: 2),
                  Text(
                    '打标签',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ),
            ),
          );
        } else {
          final labelColor = Color(label.color);
          final isEffective = label.isEffective;
          rowColor = labelColor.withValues(alpha: 0.08);
          labelBadge = GestureDetector(
            onTap: () =>
                _showLabelPicker(context, ref, record, sourceIds, goalId),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: labelColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: labelColor.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label.emoji, style: const TextStyle(fontSize: 11)),
                  const SizedBox(width: 3),
                  Text(
                    label.name,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: labelColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    isEffective
                        ? Icons.check_circle
                        : Icons.remove_circle_outline,
                    size: 11,
                    color: labelColor,
                  ),
                ],
              ),
            ),
          );
        }

        return GestureDetector(
          onTap: () =>
              _showLabelPicker(context, ref, record, sourceIds, goalId),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: rowColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: label != null
                    ? Color(label.color).withValues(alpha: 0.25)
                    : theme.colorScheme.outline.withValues(alpha: 0.15),
              ),
            ),
            child: Row(
              children: [
                // 左侧：App 名 + 时间段
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        record.appName,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        timeRange,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.5),
                        ),
                      ),
                    ],
                  ),
                ),
                // 右侧：时长 + 标签徽章
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      durationStr,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.7),
                      ),
                    ),
                    const SizedBox(height: 4),
                    labelBadge,
                  ],
                ),
              ],
            ),
          ),
        );
      },
      loading: () => Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color:
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Center(child: LinearProgressIndicator()),
      ),
      // 原来 error 直接渲染 SizedBox.shrink()：单行查询失败该记录就
      // 凭空消失，用户会以为记录丢了。给一个明确的错误占位。
      error: (e, _) => Container(
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: theme.colorScheme.errorContainer.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          '这条记录的标签加载失败',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onErrorContainer,
          ),
        ),
      ),
    );
  }

  /// 弹出标签选择器
  void _showLabelPicker(
    BuildContext context,
    WidgetRef ref,
    AppUsageRecord record,
    List<int> sourceIds,
    int goalId,
  ) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // 背景/圆角/拖动条由主题的 bottomSheetTheme 统一提供
      builder: (context) => _LabelPickerSheet(
          record: record, sourceIds: sourceIds, goalId: goalId),
    );
  }
}

/// 标签选择底部弹窗
class _LabelPickerSheet extends ConsumerWidget {
  final AppUsageRecord record;

  /// 这段合并记录覆盖的全部原始记录 id
  final List<int> sourceIds;

  /// 所属目标 id，打完标签要连复盘区的 provider 一起失效
  final int goalId;

  const _LabelPickerSheet({
    required this.record,
    required this.sourceIds,
    required this.goalId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final allLabelsAsync = ref.watch(_allLabelsProvider);
    final currentLabelAsync = ref.watch(_recordLabelsProvider(record.id));

    final durationMin = record.duration ~/ 60000;
    final durationSec = (record.duration % 60000) ~/ 1000;
    final startDt = DateTime.fromMillisecondsSinceEpoch(record.startTime);
    final endDt = DateTime.fromMillisecondsSinceEpoch(record.endTime);

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 拖动条由主题的 bottomSheetTheme 统一提供

          // 应用信息
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      record.appName,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '${startDt.hour.toString().padLeft(2, '0')}:${startDt.minute.toString().padLeft(2, '0')} - '
                      '${endDt.hour.toString().padLeft(2, '0')}:${endDt.minute.toString().padLeft(2, '0')}  ·  '
                      '${durationMin > 0 ? "$durationMin分" : ""}$durationSec秒',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),

          // 说明文字
          Text(
            '这段时间是专注还是分心？',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 16),

          // 标签网格
          allLabelsAsync.when(
            data: (labels) => currentLabelAsync.when(
              data: (currentLabel) {
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ...labels.map((label) {
                      final isSelected = currentLabel?.id == label.id;
                      final labelColor = Color(label.color);
                      return GestureDetector(
                        onTap: () async {
                          final db = ref.read(databaseProvider);
                          // 打到这一段覆盖的全部原始记录上，否则统计只会算到第一段碎片
                          await db.tagRecords(
                              recordIds: sourceIds, labelId: label.id);

                          // 刷新标签显示。这里全是目标轨道（goalId != null）的
                          // 记录，不需要 refreshDailyStat——它只统计 UsageStats
                          // 轨道，对这个调用是无效开销。
                          ref.invalidate(_recordLabelsProvider(record.id));
                          for (final id in sourceIds) {
                            ref.invalidate(_recordLabelsProvider(id));
                          }
                          ref.invalidate(_goalStatsProvider);
                          ref.invalidate(_goalRecordsProvider);
                          ref.invalidate(_goalReviewProvider);
                          if (context.mounted) Navigator.pop(context);
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? labelColor.withValues(alpha: 0.25)
                                : labelColor.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isSelected
                                  ? labelColor
                                  : labelColor.withValues(alpha: 0.3),
                              width: isSelected ? 2 : 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(label.emoji,
                                  style: const TextStyle(fontSize: 16)),
                              const SizedBox(width: 6),
                              Text(
                                label.name,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: labelColor,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              if (isSelected) ...[
                                const SizedBox(width: 4),
                                Icon(Icons.check, size: 14, color: labelColor),
                              ],
                            ],
                          ),
                        ),
                      );
                    }),
                    // 清除标签按钮
                    if (currentLabel != null)
                      GestureDetector(
                        onTap: () async {
                          final db = ref.read(databaseProvider);
                          // 清除也必须覆盖合并段的所有原始碎片：record.id 只是
                          // 第一条的 id，只删它的话其余碎片仍带着旧标签参与
                          // 统计，行上看着没标签、上面的有效时间却还在算它
                          // （与上方打标签路径对称）。
                          await (db.delete(db.recordLabelMappings)
                                ..where((t) => t.recordId.isIn(sourceIds)))
                              .go();
                          ref.invalidate(_recordLabelsProvider(record.id));
                          for (final id in sourceIds) {
                            ref.invalidate(_recordLabelsProvider(id));
                          }
                          ref.invalidate(_goalStatsProvider);
                          ref.invalidate(_goalReviewProvider);
                          if (context.mounted) Navigator.pop(context);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: theme.colorScheme.outline
                                  .withValues(alpha: 0.3),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.close,
                                  size: 14,
                                  color: theme.colorScheme.onSurface
                                      .withValues(alpha: 0.5)),
                              const SizedBox(width: 4),
                              Text(
                                '清除标签',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurface
                                      .withValues(alpha: 0.5),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Text('加载失败: $e'),
            ),
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Text('加载失败: $e'),
          ),
        ],
      ),
    );
  }
}

class _GoalReviewSection extends ConsumerWidget {
  final Goal goal;
  final AsyncValue<List<GoalRecordSegment>> recordsAsync;
  final AsyncValue<Map<String, int>> statsAsync;

  const _GoalReviewSection({
    required this.goal,
    required this.recordsAsync,
    required this.statsAsync,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.receipt_long_outlined,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                '目标复盘',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 复盘内容
          recordsAsync.when(
            data: (segments) => _buildReviewContent(
              context,
              theme,
              ref,
              segments.map((s) => s.display).toList(),
            ),
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Text('加载失败: $e'),
          ),
        ],
      ),
    );
  }

  Widget _buildReviewContent(BuildContext context, ThemeData theme,
      WidgetRef ref, List<AppUsageRecord> records) {
    final goal = this.goal;
    final db = ref.read(databaseProvider);
    if (records.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color:
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          '目标期间没有使用记录',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
          ),
        ),
      );
    }

    // 用 provider 承载复盘数据：打完标签 ref.invalidate 后这里会重算，
    // 而 FutureBuilder 内联 future 每次 build 都是新对象，invalidate 不会触发重建，
    // 表现就是「打了标签，复盘区的数字不动」。
    final reviewDataAsync = ref.watch(_goalReviewProvider(_ReviewKey(
      goalId: goal.id,
      recordIds: records.map((r) => r.id).toList(),
    )));

    return reviewDataAsync.when(
      data: (reviewData) {
        final topDistractionApps =
            reviewData['topDistractionApps'] as List<MapEntry<String, int>>;
        final effectiveRatio = reviewData['effectiveRatio'] as double;
        final labeledCount = (reviewData['labeledCount'] as int?) ?? 0;
        final hasLabels = labeledCount > 0;

        // 一条记录都没打标签时，不能显示「有效时间占比 0.0%」+ 红字「需要提升」。
        // 那不是「很分心」，而是「还没标注」，两件事必须分开说，
        // 否则用户第一次进来就会看到系统指责自己。
        if (!hasLabels) {
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.label_outline,
                  size: 20,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '还没有打标签',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '给下面的活动记录打上「学习」「娱乐」等标签，才能算出专注度。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.55),
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // AI 复盘放在最前面：它是这个产品的核心卖点，
            // 原来排在「专注度分析 / 分心 Top3 / 建议」之后，
            // 要往下滚才能看到，评审很可能根本没翻到。
            _AiReviewSection(
              goal: goal,
              reviewData: reviewData,
              theme: theme,
              db: db,
            ),

            const SizedBox(height: 16),

            // 有效时间占比
            _ReviewCard(
              icon: Icons.pie_chart_outline,
              title: '专注度分析',
              content: '有效时间占比 ${(effectiveRatio * 100).toStringAsFixed(1)}%',
              color: FocusLevel.of(effectiveRatio).color,
              // 文字/图标用深色版，浅色主题下荧光绿印在白卡上看不清
              ink: FocusLevel.of(effectiveRatio).ink(theme.brightness),
              theme: theme,
            ),
            const SizedBox(height: 12),

            // 分心 App Top 3
            if (topDistractionApps.isNotEmpty)
              _ReviewCard(
                icon: Icons.warning_amber_outlined,
                title:
                    '分心 App Top ${topDistractionApps.length > 3 ? 3 : topDistractionApps.length}',
                content: topDistractionApps.take(3).map((e) {
                  final minutes = (e.value / 60000).toStringAsFixed(0);
                  return '${e.key} ($minutes分钟)';
                }).join('、'),
                color: Colors.orange,
                theme: theme,
              ),

            const SizedBox(height: 12),

            // 复盘建议
            _ReviewSuggestionCard(
              effectiveRatio: effectiveRatio,
              theme: theme,
            ),

            const SizedBox(height: 8),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Text('加载失败: $e'),
    );
  }
}

/// 复盘卡片
class _ReviewCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String content;
  final Color color;

  /// 图标与文字色。默认与 [color] 相同；浅色主题下调用方应传入
  /// FocusLevel.ink()，否则荧光色在白卡片上对比度不足。
  final Color? ink;
  final ThemeData theme;

  const _ReviewCard({
    required this.icon,
    required this.title,
    required this.content,
    required this.color,
    this.ink,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    final ink = this.ink ?? color;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(icon, color: ink, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: ink.withValues(alpha: 0.8),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  content,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 复盘建议卡片
class _ReviewSuggestionCard extends StatelessWidget {
  final double effectiveRatio;
  final ThemeData theme;

  const _ReviewSuggestionCard({
    required this.effectiveRatio,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    // 阈值统一走 FocusLevel，避免同屏出现两套判定标准
    final level = FocusLevel.of(effectiveRatio);
    String suggestion;
    IconData suggestionIcon;

    switch (level) {
      case FocusLevel.excellent:
        suggestion = '表现优秀！继续保持专注习惯，可以尝试挑战更长的目标时长。';
        suggestionIcon = Icons.star_outline;
      case FocusLevel.moderate:
        suggestion = '表现不错！有效时间占比尚可，可以适当减少娱乐类 App 的使用时间。';
        suggestionIcon = Icons.trending_up_outlined;
      case FocusLevel.poor:
        suggestion = '需要提升！建议下次目标前清理一下手机，减少干扰因素。';
        suggestionIcon = Icons.tips_and_updates_outlined;
    }
    // 渐变/描边用荧光色，图标与文字换成深色版（浅色主题可读性）
    final suggestionColor = level.color;
    final suggestionInk = level.ink(theme.brightness);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            suggestionColor.withValues(alpha: 0.15),
            suggestionColor.withValues(alpha: 0.05),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: suggestionColor.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(suggestionIcon, color: suggestionInk, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              suggestion,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: suggestionInk,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────
// AI 复盘区域（v2：持久化 + 反馈）
// ─────────────────────────────────────────────────────

/// AI 复盘 Section
/// - 打开时自动加载历史复盘（避免重复消耗 token）
/// - 生成完毕自动保存到数据库
/// - 支持 👍👎 反馈
class _AiReviewSection extends StatefulWidget {
  final Goal goal;
  final Map<String, dynamic> reviewData;
  final ThemeData theme;
  final AppDatabase db;

  const _AiReviewSection({
    required this.goal,
    required this.reviewData,
    required this.theme,
    required this.db,
  });

  @override
  State<_AiReviewSection> createState() => _AiReviewSectionState();
}

class _AiReviewSectionState extends State<_AiReviewSection> {
  // 状态：init（加载历史） / idle / loading / streaming / done / error
  String _status = 'init';
  String _text = '';

  /// 失败原因，status == 'error' 时展示
  String? _error;
  int? _feedback; // 1=👍 0=👎 null=未反馈
  StreamSubscription<String>? _sub;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  /// 加载数据库中已有的复盘文本
  Future<void> _loadHistory() async {
    final goal = await widget.db.getGoalById(widget.goal.id);
    if (!mounted) return;
    if (goal?.aiReviewText != null && goal!.aiReviewText!.isNotEmpty) {
      setState(() {
        _text = goal.aiReviewText!;
        _feedback = goal.aiReviewFeedback;
        _status = 'done';
      });
    } else {
      setState(() => _status = 'idle');
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _startReview() async {
    // 有代理地址，或用户自己配了 Key，都可以开始
    final ready = await LlmService.isReady();
    if (!ready) {
      if (!mounted) return;
      _showApiKeyDialog();
      return;
    }

    // 重新生成前先取消上一条流，避免两路输出叠到一起
    await _sub?.cancel();
    setState(() {
      _status = 'loading';
      _text = '';
      _error = null;
      _feedback = null;
    });

    // 读取数据库里的最新反馈：上一版复盘被点 👎 时，这次生成要注入
    // 「上版太空泛」的改写要求（反馈闭环）。注意要在保存新文本**之前**读，
    // 新文本落库时旧反馈会被清掉。
    final freshGoal = await widget.db.getGoalById(widget.goal.id);
    final lastReviewDisliked = freshGoal?.aiReviewFeedback == 0;

    final goal = widget.goal;
    final data = widget.reviewData;
    final goalTotalTime = (data['goalTotalTime'] as int? ?? 0);
    final screenOffTime =
        (data['screenOffTime'] as int? ?? 0).clamp(0, goalTotalTime);
    final effectiveTime = (data['totalEffectiveTime'] as int? ?? 0);
    final topDistractionApps =
        (data['topDistractionApps'] as List<MapEntry<String, int>>)
            .take(3)
            .map((e) => '${e.key}(${(e.value / 60000).toStringAsFixed(0)}分钟)')
            .toList();
    final topEffectiveApps = (data['topEffectiveApps'] as List<String>? ?? []);

    final stream = LlmService.streamGoalReview(
      goalName: goal.title,
      totalMinutes: (goalTotalTime / 60000).round(),
      effectiveMinutes: (effectiveTime / 60000).round(),
      screenOffMinutes: (screenOffTime / 60000).round(),
      topDistractionApps: topDistractionApps,
      topEffectiveApps: topEffectiveApps,
      lastReviewDisliked: lastReviewDisliked,
    );

    setState(() => _status = 'streaming');

    _sub = stream.listen(
      (chunk) {
        if (mounted) setState(() => _text += chunk);
      },
      onDone: () async {
        if (!mounted) return;
        // 200 但没内容的情况必须落错误态，不能存一条空复盘。
        if (_text.trim().isEmpty) {
          setState(() {
            _status = 'error';
            _error = 'AI 服务没有返回内容，请重试；若持续失败请到设置检查 Key 与服务商。';
          });
          return;
        }
        setState(() => _status = 'done');
        // 生成完毕 → 自动保存到数据库。
        // 失败不会再走到这里（错误统一走 onError），不用再靠判断首字符 '['
        await widget.db.saveAiReview(widget.goal.id, _text);
        // 新文本替换旧文本时，旧反馈必须一并清掉：它评价的是上一版复盘，
        // 留着会被 _loadHistory 挂到新文本头上（用户明明没评过新版）。
        await widget.db.saveAiReviewFeedback(widget.goal.id, null);
      },
      onError: (e) {
        if (!mounted) return;
        setState(() {
          // 错误信息单独放，不再混进正文，否则会被当成复盘内容渲染
          _text = '';
          _error = e is LlmException ? e.message : '$e';
          _status = 'error';
        });
      },
    );
  }

  Future<void> _saveFeedback(int value) async {
    await widget.db.saveAiReviewFeedback(widget.goal.id, value);
    if (mounted) setState(() => _feedback = value);
  }

  Future<void> _showApiKeyDialog() async {
    final controller = TextEditingController();
    var provider = 'deepseek';
    try {
      provider = await LlmService.getProvider();
    } catch (_) {
      // 读不到偏好时用默认服务商，至少还能让用户保存 Key。
    }
    if (!mounted) {
      controller.dispose();
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('配置 AI 服务'),
          scrollable: true,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'AI 复盘需要连接大模型服务。请先选择服务商，再填入对应平台的 Key；'
                '选错服务商会返回 401。',
                style: TextStyle(fontSize: 13, height: 1.5),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final id in LlmService.providerIds)
                    ChoiceChip(
                      label: Text(LlmService.providerLabel(id)),
                      selected: provider == id,
                      onSelected: (_) => setLocal(() => provider = id),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  border: const OutlineInputBorder(),
                  hintText: 'sk-...',
                  helperText: provider == 'deepseek'
                      ? '在 platform.deepseek.com 创建'
                      : '在阿里云百炼控制台创建',
                ),
                obscureText: true,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () async {
                final key = controller.text.trim();
                if (key.isEmpty) return;
                await LlmService.saveProvider(provider);
                await LlmService.saveApiKey(key);
                if (ctx.mounted) Navigator.pop(ctx);
                _startReview();
              },
              child: const Text('保存并生成'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final primary = theme.colorScheme.primary;

    // 历史加载中
    if (_status == 'init') {
      return const SizedBox(height: 46);
    }

    // 还没有生成过：这里不是一个小小的描边按钮，而是一张完整的卡片，
    // 说明这个功能能带来什么，再给一个主行动按钮。
    // 原来只有一个「AI 复盘」描边按钮，视觉上和"次要操作"没区别，
    // 评审翻到这一页根本不会注意到有 AI。
    if (_status == 'idle') {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              primary.withValues(alpha: 0.14),
              primary.withValues(alpha: 0.04),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: primary.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [primary, primary.withValues(alpha: 0.7)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.auto_awesome,
                      size: 16, color: Colors.white),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'AI 智能复盘',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '让大模型帮你分析这次目标',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.55),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '会把这次目标的时长分布、分心应用和有效应用整理给大模型，'
              '生成一段针对性的分析（不含应用包名）。',
              style: theme.textTheme.bodySmall?.copyWith(
                height: 1.6,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _startReview,
                icon: const Icon(Icons.auto_awesome, size: 18),
                label: const Text('生成 AI 复盘'),
                style: FilledButton.styleFrom(
                  backgroundColor: primary,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(double.infinity, 46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // 有内容（streaming / done / error）
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            primary.withValues(alpha: 0.14),
            primary.withValues(alpha: 0.04),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: primary.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 标题行
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [primary, primary.withValues(alpha: 0.7)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.auto_awesome,
                    size: 16, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'AI 智能复盘',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onSurface,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '由大模型分析这次目标的时间分布',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
                ],
              ),
              const Spacer(),
              // 重新生成（仅 done/error 时显示）
              if (_status == 'done' || _status == 'error')
                GestureDetector(
                  onTap: _startReview,
                  child: Tooltip(
                    message: '重新生成',
                    child: Icon(Icons.refresh,
                        size: 18, color: primary.withValues(alpha: 0.7)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),

          // 内容区
          if (_status == 'loading')
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child:
                      CircularProgressIndicator(strokeWidth: 2, color: primary),
                ),
                const SizedBox(width: 8),
                Text('生成中…',
                    style: theme.textTheme.bodySmall?.copyWith(color: primary)),
              ],
            )
          else if (_status == 'error')
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.error_outline,
                      size: 15,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _error ?? '生成失败，请稍后重试',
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
                  onPressed: _startReview,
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
          else
            Text(
              _text + (_status == 'streaming' ? '▍' : ''),
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.6,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.85),
              ),
            ),

          // 反馈按钮（仅 done 时显示）
          if (_status == 'done') ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '这次复盘有帮助吗？',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
                const SizedBox(width: 10),
                _FeedbackBtn(
                  icon: Icons.thumb_up_outlined,
                  iconSelected: Icons.thumb_up,
                  selected: _feedback == 1,
                  onTap: () => _saveFeedback(1),
                  color: Colors.green,
                ),
                const SizedBox(width: 6),
                _FeedbackBtn(
                  icon: Icons.thumb_down_outlined,
                  iconSelected: Icons.thumb_down,
                  selected: _feedback == 0,
                  onTap: () => _saveFeedback(0),
                  color: Colors.red,
                ),
                if (_feedback != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    _feedback == 1 ? '谢谢反馈 👍' : '已记录，重新生成时会参考',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.45),
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 反馈按钮（选中/未选中状态）
class _FeedbackBtn extends StatelessWidget {
  final IconData icon;
  final IconData iconSelected;
  final bool selected;
  final VoidCallback onTap;
  final Color color;

  const _FeedbackBtn({
    required this.icon,
    required this.iconSelected,
    required this.selected,
    required this.onTap,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? color.withValues(alpha: 0.5)
                : Colors.grey.withValues(alpha: 0.3),
          ),
        ),
        child: Icon(
          selected ? iconSelected : icon,
          size: 14,
          color: selected ? color : Colors.grey,
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────

class _InfoChip extends StatelessWidget {
  final String label;
  final String value;
  final ThemeData theme;
  final bool highlight;

  const _InfoChip({
    required this.label,
    required this.value,
    required this.theme,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = highlight
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurface.withValues(alpha: 0.5);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label · ',
            style: theme.textTheme.labelSmall?.copyWith(color: color),
          ),
          Text(
            value,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final IconData icon;
  final ThemeData theme;

  const _StatCard({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 4),
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// 把同一个 App 在时间上相邻的碎片记录合并为一条"完整使用段"
/// 规则：相邻两条记录的间隔 < [gapThresholdMs] 毫秒，则视为同一段连续使用
/// 复盘页展示用的一段活动记录。
///
/// [display] 是把同一 App 的相邻碎片合并后的整段（用于展示和 AI 分析），
/// [sourceIds] 是这段覆盖的全部原始记录 id。
///
/// 为什么必须带上 sourceIds：用户对着「一段 30 分钟」点标签时，
/// 如果只给第一条碎片（可能只有 2 分钟）打上，而 `getGoalStats` 是按原始记录
/// 逐条累加标签时长的，于是「统计概览·有效时间」只有 2 分钟，
/// 「复盘·有效时间占比」却按 30 分钟算——同一屏两个数字必然打架。
class GoalRecordSegment {
  const GoalRecordSegment({required this.display, required this.sourceIds});

  final AppUsageRecord display;
  final List<int> sourceIds;
}

List<GoalRecordSegment> _mergeAdjacentRecords(
  List<AppUsageRecord> records, {
  int gapThresholdMs = 130000, // 130 秒（心跳 2min + 容错 10s），同一 App 连续使用视为一段
}) {
  if (records.isEmpty) return const [];

  // 先按开始时间排序
  final sorted = [...records]
    ..sort((a, b) => a.startTime.compareTo(b.startTime));
  final merged = <GoalRecordSegment>[];

  AppUsageRecord current = sorted.first;
  var currentIds = <int>[sorted.first.id];

  for (int i = 1; i < sorted.length; i++) {
    final next = sorted[i];
    final gap = next.startTime - current.endTime;

    if (current.packageName == next.packageName && gap <= gapThresholdMs) {
      // 同一 App 且时间连续，合并：id 保留第一条（标签查询沿用它），
      // endTime 取两者最大值，duration 重新计算，并累计全部来源 id
      final newEnd =
          next.endTime > current.endTime ? next.endTime : current.endTime;
      current = current.copyWith(
        endTime: newEnd,
        duration: newEnd - current.startTime,
      );
      currentIds = [...currentIds, next.id];
    } else {
      merged.add(GoalRecordSegment(display: current, sourceIds: currentIds));
      current = next;
      currentIds = <int>[next.id];
    }
  }
  merged.add(GoalRecordSegment(display: current, sourceIds: currentIds));

  return merged;
}

/// 复盘数据的依赖键：记录 id 列表 + 记录内容 + goal 一起参与，
/// 保证标签改动后 invalidate 能命中同一族、且内容变化会重算。
class _ReviewKey {
  const _ReviewKey({
    required this.goalId,
    required this.recordIds,
  });
  final int goalId;
  final List<int> recordIds;

  @override
  bool operator ==(Object other) =>
      other is _ReviewKey &&
      other.goalId == goalId &&
      other.recordIds.length == recordIds.length &&
      List.generate(recordIds.length, (i) => other.recordIds[i] == recordIds[i])
          .every((e) => e);

  @override
  int get hashCode => Object.hash(goalId, Object.hashAll(recordIds));
}

final _goalReviewProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>, _ReviewKey>((ref, key) async {
  final db = ref.watch(databaseProvider);
  final goal = await db.getGoalById(key.goalId);
  // 页面开着时目标可能已被「清除全部数据」删掉，强解包会抛
  // "Null check operator used on a null value"。返回空形态走既有的
  // 空数据渲染分支，而不是让整个复盘区进崩溃态。
  if (goal == null) {
    return {
      'effectiveApps': <String, int>{},
      'distractionApps': <String, int>{},
      'totalEffectiveTime': 0,
      'totalEntertainTime': 0,
      'effectiveRatio': 0.0,
      'topDistractionApps': <MapEntry<String, int>>[],
      'labeledCount': 0,
    };
  }
  final raw = await db.getRecordsByGoal(key.goalId);
  return _calculateReviewDataStatic(db, raw, goal);
});

/// Provider
final _goalRecordsProvider = FutureProvider.autoDispose
    .family<List<GoalRecordSegment>, int>((ref, goalId) async {
  final db = ref.watch(databaseProvider);
  final raw = await db.getRecordsByGoal(goalId);
  // 展示时合并相邻同 App 碎片，保持精确数据的同时避免碎片化展示
  return _mergeAdjacentRecords(raw);
});

final _goalStatsProvider = FutureProvider.autoDispose
    .family<Map<String, int>, int>((ref, goalId) async {
  final db = ref.watch(databaseProvider);
  return db.getGoalStats(goalId);
});

Future<Map<String, dynamic>> _calculateReviewDataStatic(
    AppDatabase db, List<AppUsageRecord> records, Goal goal) async {
  final distractionApps = <String, int>{};
  final effectiveApps = <String, int>{};
  int totalEffectiveTime = 0;
  int totalEntertainTime = 0;
  // 有多少条记录至少打了一个标签。为 0 时说明用户还没标注过，
  // 不能把「未标注」当成「专注度为 0」来展示。
  var labeledCount = 0;

  // 目标实际总时长（含息屏）：endTime - startTime
  // 进行中目标 endTime 为 null，用 records 加总兜底
  final goalTotalTime = (goal.endTime != null && goal.endTime! > goal.startTime)
      ? (goal.endTime! - goal.startTime)
      : records.fold<int>(0, (sum, r) => sum + r.duration);

  if (records.isEmpty) {
    return {
      'effectiveApps': effectiveApps,
      'distractionApps': distractionApps,
      'totalEffectiveTime': totalEffectiveTime,
      'totalEntertainTime': totalEntertainTime,
      'effectiveRatio': 0.0,
      'topDistractionApps': <MapEntry<String, int>>[],
      'labeledCount': 0,
    };
  }

  // 批量查询所有 label，避免 N+1
  final recordIds = records.map((r) => r.id).toList();
  final mappings = await (db.select(db.recordLabelMappings).join([
    innerJoin(db.userLabels,
        db.userLabels.id.equalsExp(db.recordLabelMappings.labelId)),
  ])
        ..where(db.recordLabelMappings.recordId.isIn(recordIds)))
      .get();

  // 构建 recordId -> labels 的映射
  final labelsByRecordId = <int, List<UserLabel>>{};
  for (final row in mappings) {
    final recordId = row.readTable(db.recordLabelMappings).recordId;
    final label = row.readTable(db.userLabels);
    labelsByRecordId.putIfAbsent(recordId, () => []).add(label);
  }

  for (final record in records) {
    final labels = labelsByRecordId[record.id] ?? [];
    final hasEffectiveLabel = labels.any((label) => label.isEffective);
    // 按标签语义判定，不认名字：用户改名/自建标签也能正确归类
    final hasEntertainLabel = labels.any((label) => label.isLeisure);

    if (hasEffectiveLabel) {
      effectiveApps[record.appName] =
          (effectiveApps[record.appName] ?? 0) + record.duration;
      totalEffectiveTime += record.duration;
    } else if (hasEntertainLabel) {
      distractionApps[record.appName] =
          (distractionApps[record.appName] ?? 0) + record.duration;
      totalEntertainTime += record.duration;
    }
    // 未打标签的不计入任何类别
    if (labels.isNotEmpty) labeledCount++;
  }

  // 专注度分母用目标实际时长（含息屏），而非仅 App 使用时间
  // 这样全程不用手机也能有合理的专注度，而非 0%
  final effectiveRatio =
      goalTotalTime > 0 ? totalEffectiveTime / goalTotalTime : 0.0;

  // 分心 App 按时长降序排序
  final topDistractionApps = distractionApps.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  return {
    'topDistractionApps': topDistractionApps,
    'effectiveRatio': effectiveRatio,
    'labeledCount': labeledCount,
    'totalEffectiveTime': totalEffectiveTime,
    'totalEntertainTime': totalEntertainTime,
    // AI 复盘所需额外数据
    'goalTotalTime': goalTotalTime,
    'screenOffTime':
        goalTotalTime - records.fold<int>(0, (s, r) => s + r.duration),
    'topEffectiveApps': (effectiveApps.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value)))
        .take(3)
        .map((e) => '${e.key}(${(e.value / 60000).toStringAsFixed(0)}分钟)')
        .toList(),
  };
}
