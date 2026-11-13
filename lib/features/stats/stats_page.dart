import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import '../../core/database/app_database.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/day_range.dart';
import '../../core/utils/time_formatter.dart';
import '../../core/services/usage_stats_service.dart';
import '../../core/widgets/page_header.dart';
import '../goals/widgets/permission_status_banner.dart';

// 统计页日期范围类型
enum StatsRange { week, month }

final statsRangeProvider = StateProvider<StatsRange>((ref) => StatsRange.week);

// 全天应用分布。
//
// 唯一可信口径是**本地事件会话**：
// 1. 数据库里的 UsageStats 记录是同步时按事件流重建的，起止时间真实；
// 2. 数据库为空时（刚清空缓存/还没同步）再从系统事件流现算；
// 3. 不再使用 queryUsageStats(INTERVAL_DAILY) 的累计值——它在历史日期上
//    会返回今天的日桶，导致「10/20 的系统使用 = 10/21 早上的 15 分钟」。
final dailyAppUsageProvider = FutureProvider.family<Map<String, int>, DateTime>(
  (ref, date) async {
    final db = ref.watch(databaseProvider);

    // 只用 UsageStats 来源记录，避免目标监控的重复计时。
    final records = await db.getUsageStatsRecordsByDate(date);
    if (records.isNotEmpty) {
      final appDuration = <String, int>{};
      for (final r in records) {
        if (r.duration <= 0) continue;
        appDuration[r.appName] = (appDuration[r.appName] ?? 0) + r.duration;
      }
      if (appDuration.isNotEmpty) return appDuration;
    }

    // 本地还没有落库时，直接从系统事件流还原。查询范围严格限定在当天，
    // 历史日期也一样，不会再混入“当前日桶”。
    try {
      final service = ref.read(usageStatsServiceProvider);
      final totals = await service.queryDailyAppTotals(date);
      final appDuration = <String, int>{};
      for (final item in totals) {
        if (item.durationMs <= 0) continue;
        appDuration[item.appName] =
            (appDuration[item.appName] ?? 0) + item.durationMs;
      }
      return appDuration;
    } catch (_) {
      return {};
    }
  },
);

final dailyAppStatsProvider = FutureProvider.family<Map<String, int>, DateTime>(
  (ref, date) async {
    final allApps = await ref.watch(dailyAppUsageProvider(date).future);
    return _topSeven(allApps);
  },
);

Map<String, int> _topSeven(Map<String, int> values) {
  final sorted = values.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final result = <String, int>{};
  var otherDuration = 0;
  for (var i = 0; i < sorted.length; i++) {
    if (i < 7) {
      result[sorted[i].key] = sorted[i].value;
    } else {
      otherDuration += sorted[i].value;
    }
  }
  if (otherDuration > 0) result['其他'] = otherDuration;
  return result;
}

final dailyUsageTotalProvider =
    FutureProvider.family<int, DateTime>((ref, date) async {
  final stats = await ref.watch(dailyAppUsageProvider(date).future);
  return stats.values.fold<int>(0, (sum, value) => sum + value);
});

// ✅ 获取今日目标统计
final todayGoalStatsProvider =
    FutureProvider<Map<String, dynamic>>((ref) async {
  final db = ref.watch(databaseProvider);
  final now = DateTime.now();
  final dayStart = DateTime(now.year, now.month, now.day);

  // 获取今日的所有目标
  final allGoals = await db.getAllGoals();
  final todayGoals = allGoals
      .where((g) => g.startTime >= dayStart.millisecondsSinceEpoch)
      .toList();

  final totalGoals = todayGoals.length;
  final completedGoals =
      todayGoals.where((g) => g.status == 'completed').length;
  final userCompletedGoals =
      todayGoals.where((g) => g.completed == true).length;

  // 计算自评完成率
  final completionRate =
      completedGoals > 0 ? userCompletedGoals / completedGoals : 0.0;

  // 计算目标期间手机使用总时长（用于 AI 复盘报告的专注度分母）
  int totalPhoneUsage = 0;
  for (final goal in todayGoals) {
    final records = await db.getRecordsByGoal(goal.id);
    totalPhoneUsage += records.fold(0, (sum, r) => sum + r.duration);
  }

  // ✅ 全天手机使用总时长
  // 直接复用下方分布图的数据源，保证「概览里的手机使用」和「扇形图总和」
  // 永远来自同一个口径、同一份数据。之前这里是独立统计"今日目标期间"的时长，
  // 没有目标时恒为 0，与扇形图的全天数据摆在一起必然自相矛盾。
  final appDistribution =
      await ref.watch(dailyAppStatsProvider(dayStart).future);
  final todayTotalUsage =
      appDistribution.values.fold<int>(0, (sum, v) => sum + v);

  return {
    'totalGoals': totalGoals,
    'completedGoals': completedGoals,
    'userCompletedGoals': userCompletedGoals,
    'completionRate': completionRate,
    'totalPhoneUsage': totalPhoneUsage,
    'todayTotalUsage': todayTotalUsage,
  };
});

// ✅ 获取目标期间App使用Top 5
final goalTopAppsProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final db = ref.watch(databaseProvider);
  final now = DateTime.now();
  final range = ref.watch(statsRangeProvider);

  DateTime startDate;
  // 统一取当天零点：周视图如果带当前时刻，「今天算不算在内」会随当前
  // 是上午还是深夜变化，和月视图（本来就是零点）口径不一致。
  final todayStart = DateTime(now.year, now.month, now.day);
  if (range == StatsRange.week) {
    startDate = todayStart.subtract(const Duration(days: 6));
  } else {
    startDate = oneMonthAgo(now);
  }

  // 获取范围内的所有已完成目标
  final allGoals = await db.getAllGoals();
  final goals = allGoals
      .where((g) => g.status == 'completed')
      .where((g) =>
          g.endTime != null && g.endTime! >= startDate.millisecondsSinceEpoch)
      .toList();

  if (goals.isEmpty) return [];

  // 按包名统计总时长
  final appDuration = <String, int>{};
  final appNameMap = <String, String>{};

  for (final goal in goals) {
    final records = await db.getRecordsByGoal(goal.id);
    for (final record in records) {
      appDuration[record.packageName] =
          (appDuration[record.packageName] ?? 0) + record.duration;
      appNameMap[record.packageName] = record.appName;
    }
  }

  // 排序取Top 5
  final sorted = appDuration.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  return sorted
      .take(5)
      .map((e) => {
            'packageName': e.key,
            'appName': appNameMap[e.key]!,
            'duration': e.value,
          })
      .toList();
});

// ✅ 获取自评完成率趋势
final completionRateTrendProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final db = ref.watch(databaseProvider);
  final now = DateTime.now();
  final range = ref.watch(statsRangeProvider);

  DateTime startDate;
  // 统一取当天零点：周视图如果带当前时刻，「今天算不算在内」会随当前
  // 是上午还是深夜变化，和月视图（本来就是零点）口径不一致。
  final todayStart = DateTime(now.year, now.month, now.day);
  if (range == StatsRange.week) {
    startDate = todayStart.subtract(const Duration(days: 6));
  } else {
    startDate = oneMonthAgo(now);
  }

  // 获取范围内的所有已完成目标
  final allGoals = await db.getAllGoals();
  final goals = allGoals
      .where((g) => g.status == 'completed')
      .where((g) =>
          g.endTime != null && g.endTime! >= startDate.millisecondsSinceEpoch)
      .toList();

  if (goals.isEmpty) return [];

  // 按日期分组统计
  final trendMap = <String, Map<String, dynamic>>{};

  for (final goal in goals) {
    final date = DateTime.fromMillisecondsSinceEpoch(goal.endTime!);
    final dateKey = DateFormat('yyyy-MM-dd').format(date);

    if (!trendMap.containsKey(dateKey)) {
      trendMap[dateKey] = {
        'date': date,
        'totalCompleted': 0,
        'userCompleted': 0,
      };
    }

    trendMap[dateKey]!['totalCompleted'] =
        trendMap[dateKey]!['totalCompleted'] + 1;
    if (goal.completed == true) {
      trendMap[dateKey]!['userCompleted'] =
          trendMap[dateKey]!['userCompleted'] + 1;
    }
  }

  // 计算每日完成率。
  // 必须按日期排序：getAllGoals 按 startTime 降序返回，goals 的遍历顺序
  // 是时间倒序，直接 values.toList() 会让折线图从右往左画（时间倒退）。
  final trend = trendMap.values.map((data) {
    final totalCompleted = data['totalCompleted'] as int;
    final userCompleted = data['userCompleted'] as int;
    final rate = totalCompleted > 0 ? userCompleted / totalCompleted : 0.0;

    return {
      ...data,
      'completionRate': rate,
    };
  }).toList()
    ..sort((a, b) =>
        (a['date'] as DateTime).compareTo(b['date'] as DateTime));
  return trend;
});

class StatsPage extends ConsumerWidget {
  const StatsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final range = ref.watch(statsRangeProvider);
    // 今日 App 分布（和时间轴同源，规范化日期作为 key）
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final labelStatsAsync = ref.watch(dailyAppStatsProvider(today));

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          const AppPageHeader(
            title: '统计',
            subtitle: '看见时间去了哪里',
            actions: [SyncStatusPill(compact: true)],
          ),
          const PermissionStatusBanner(),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 今日概览卡片
                  _TodayGoalOverviewCard(
                    statsAsync: ref.watch(todayGoalStatsProvider),
                  ),

                  const SizedBox(height: 16),

                  // 今日洞察已经并入「小智」聊天流。统计页只保留数据图表，
                  // 避免同一个功能在两处入口、两套状态、两份缓存。
                  // 全天应用使用分布。
                  // 这里原来会「有标签就切成标签分布」，于是只打了 1 个标签的用户
                  // 看到的是一张「99% 其他 + 1% 学习」的图——既看不出用了什么，
                  // 也说不出问题在哪。按 App 统计才对「我这一天花在哪」有信息量。
                  _LabelPieChart(
                    statsAsync: labelStatsAsync,
                    title: '今日应用分布',
                  ),

                  const SizedBox(height: 16),

                  // 目标期间App使用Top 5
                  _GoalTopAppsChart(
                      topAppsAsync: ref.watch(goalTopAppsProvider)),

                  const SizedBox(height: 16),

                  // 完成率趋势
                  Row(
                    children: [
                      Text(
                        '完成率趋势',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      _RangeToggle(
                        selected: range,
                        onChanged: (r) =>
                            ref.read(statsRangeProvider.notifier).state = r,
                      ),
                    ],
                  ),

                  const SizedBox(height: 12),

                  // 完成率折线图
                  _CompletionRateTrendChart(
                      trendAsync: ref.watch(completionRateTrendProvider)),

                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// 今日概览卡片
class _TodayGoalOverviewCard extends StatelessWidget {
  final AsyncValue<Map<String, dynamic>> statsAsync;
  const _TodayGoalOverviewCard({required this.statsAsync});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return statsAsync.when(
      data: (data) {
        final totalGoals = data['totalGoals'] as int;
        final completedGoals = data['completedGoals'] as int;
        final userCompletedGoals = data['userCompletedGoals'] as int;
        final completionRate = data['completionRate'] as double;
        final todayTotalUsage = (data['todayTotalUsage'] as int?) ?? 0;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '今日概览',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      DateFormat('MM/dd').format(DateTime.now()),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.4),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    _StatItem(
                      label: '目标数',
                      value: '$totalGoals',
                      color: AppTheme.primaryColor,
                    ),
                    const SizedBox(width: 16),
                    _StatItem(
                      label: '已完成',
                      value: '$completedGoals',
                      color: AppTheme.secondaryInk(theme.brightness),
                    ),
                    const SizedBox(width: 16),
                    _StatItem(
                      label: '自评完成',
                      value: '$userCompletedGoals',
                      color: AppTheme.successInk(theme.brightness),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _StatItem(
                      label: '自评完成率',
                      value: '${(completionRate * 100).toStringAsFixed(0)}%',
                      color: completionRate > 0.5
                          ? AppTheme.secondaryInk(theme.brightness)
                          : AppTheme.accentInk(theme.brightness),
                    ),
                    const SizedBox(width: 16),
                    _StatItem(
                      label: '使用总时长',
                      value: todayTotalUsage.formatDurationShort(),
                      color: AppTheme.primaryColor,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // 完成率进度条
                if (completedGoals > 0) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: completionRate.clamp(0.0, 1.0),
                      backgroundColor:
                          theme.colorScheme.onSurface.withValues(alpha: 0.08),
                      valueColor:
                          AlwaysStoppedAnimation(AppTheme.secondaryColor),
                      minHeight: 8,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '完成率: ${(completionRate * 100).toStringAsFixed(1)}%',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppTheme.secondaryColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
      loading: () => const Card(
        child: SizedBox(
          height: 150,
          child: Center(child: CircularProgressIndicator()),
        ),
      ),
      error: (e, st) => Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '⚠️ 数据加载失败',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.error,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '错误: ${e.toString()}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatItem({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

// 目标期间App使用Top 5条形图
class _GoalTopAppsChart extends StatelessWidget {
  final AsyncValue<List<Map<String, dynamic>>> topAppsAsync;
  const _GoalTopAppsChart({required this.topAppsAsync});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '目标期间App使用Top 5',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 16),
            topAppsAsync.when(
              data: (topApps) {
                if (topApps.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('暂无数据,先完成一个目标吧'),
                    ),
                  );
                }

                final maxDuration = topApps.first['duration'] as int;

                return Column(
                  children: topApps.asMap().entries.map((entry) {
                    final index = entry.key;
                    final app = entry.value;
                    final duration = app['duration'] as int;
                    final widthRatio =
                        maxDuration > 0 ? duration / maxDuration : 0.0;

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '${index + 1}.',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: theme.colorScheme.primary,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  app['appName'] as String,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w500),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                duration.formatDurationShort(),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: widthRatio,
                              backgroundColor: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.08),
                              valueColor:
                                  AlwaysStoppedAnimation(AppTheme.primaryColor),
                              minHeight: 6,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                );
              },
              loading: () => const SizedBox(
                height: 150,
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, st) => SizedBox(
                height: 150,
                child: Center(
                  child: Text('加载失败: $e'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 完成率趋势折线图
class _CompletionRateTrendChart extends StatelessWidget {
  final AsyncValue<List<Map<String, dynamic>>> trendAsync;
  const _CompletionRateTrendChart({required this.trendAsync});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          height: 180,
          child: trendAsync.when(
            data: (trend) {
              if (trend.isEmpty) {
                return const Center(child: Text('暂无趋势数据'));
              }

              return LineChart(
                LineChartData(
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    getDrawingHorizontalLine: (v) => FlLine(
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.06),
                      strokeWidth: 1,
                    ),
                  ),
                  titlesData: FlTitlesData(
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 32,
                        getTitlesWidget: (v, _) {
                          final rate = v.toInt();
                          return Text(
                            '$rate%',
                            style: TextStyle(
                              fontSize: 10,
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.4),
                            ),
                          );
                        },
                        interval: 20,
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 32,
                        getTitlesWidget: (v, _) {
                          final i = v.toInt();
                          if (i >= 0 && i < trend.length) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                DateFormat('M/d').format(trend[i]['date']),
                                style: TextStyle(
                                  fontSize: 10,
                                  color: theme.colorScheme.onSurface
                                      .withValues(alpha: 0.4),
                                ),
                              ),
                            );
                          }
                          return const SizedBox.shrink();
                        },
                        // 月视图有 30 个点，逐点标日期会挤成一团；
                        // 按数量抽稀，最多显示 6 个标签
                        interval:
                            (trend.length / 6).ceilToDouble().clamp(1, 99),
                      ),
                    ),
                    rightTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  lineBarsData: [
                    LineChartBarData(
                      spots: List.generate(trend.length, (i) {
                        return FlSpot(
                          i.toDouble(),
                          (trend[i]['completionRate'] as double) * 100,
                        );
                      }),
                      isCurved: true,
                      color: AppTheme.secondaryColor,
                      barWidth: 2.5,
                      // 只有一个数据点时必须显示圆点：fl_chart 对单点曲线
                      // 不画任何线，关掉圆点就是一片空白坐标轴。
                      dotData: FlDotData(show: trend.length == 1),
                      belowBarData: BarAreaData(
                        show: true,
                        color: AppTheme.secondaryColor.withValues(alpha: 0.08),
                      ),
                    ),
                  ],
                ),
              );
            },
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, st) => const Center(
              child: Text('加载失败'),
            ),
          ),
        ),
      ),
    );
  }
}

// ✅ 全天应用分布饼图。
// 历史上这里有第二种形态（有标签时显示标签分布），后已固定为应用分布：
// 「标签占比」在目标报告页里已经有更准确的按目标归因版本，
// 全天维度没有标签的部分太大，饼图会以「未标注」为主，没有阅读价值。
class _LabelPieChart extends StatefulWidget {
  final AsyncValue<Map<String, int>> statsAsync;

  /// 图表标题，由调用方根据实际数据类型传入
  final String title;
  const _LabelPieChart({required this.statsAsync, this.title = '今日使用分布'});

  @override
  State<_LabelPieChart> createState() => _LabelPieChartState();
}

class _LabelPieChartState extends State<_LabelPieChart> {
  int touchedIndex = -1;

  /// 多色但成组：色相拉开保证辨识度，明度与饱和度统一保证不刺眼。
  ///
  /// 前后试过两版都不对：
  /// - 最早用 AppTheme.tag*（8 个分类语义色，本是给「学习/工作/娱乐…」标签用的），
  ///   被按数组下标分给了应用名。8 个高饱和原色同时上阵是一道彩虹，而且颜色
  ///   含义和内容完全对不上（王者荣耀拿到的是"学习"蓝）。
  /// - 改成紫色单色系后又太闷，六片同色相，看不出谁是谁。
  ///
  /// 现在这套：色相均匀铺开，全部压在同一档明度与饱和度上，
  /// 每片都能区分，整体又不跳。
  static const _sliceColors = [
    Color(0xFF6C63FF), // 紫（主色）
    Color(0xFF3A9BDC), // 蓝
    Color(0xFF39B98A), // 青绿
    Color(0xFFF0A93B), // 琥珀
    Color(0xFFEC6E8A), // 玫瑰
  ];
  static const _otherColor = Color(0xFFC3C8D4);
  static const _maxSlices = 6;

  /// 只保留前 5 项，其余合并成"其他"。
  ///
  /// 注意：上游 `dailyAppStatsProvider` 已经可能带一个聚合的「其他」
  /// （Top7 之外的应用），这里不能再无条件追加一个同名项，否则会出现
  /// 两个「其他」——截图里 25 分钟和 56 分钟两块就是这么来的。
  List<MapEntry<String, int>> _topEntries(Map<String, int> data) {
    final existingOther = data.entries
        .where((e) => e.key == '其他')
        .fold<int>(0, (sum, e) => sum + e.value);
    final realApps = data.entries.where((e) => e.key != '其他').toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // 真实应用 + 一个「其他」不超过上限：直接返回，保留原有聚合。
    if (realApps.length + (existingOther > 0 ? 1 : 0) <= _maxSlices) {
      return [
        ...realApps,
        if (existingOther > 0) MapEntry('其他', existingOther),
      ];
    }

    final head = realApps.take(_maxSlices - 1).toList();
    final rest = existingOther +
        realApps.skip(_maxSlices - 1).fold<int>(0, (sum, e) => sum + e.value);
    return [...head, MapEntry('其他', rest)];
  }

  Color _colorOf(int index, String label) =>
      label == '其他' ? _otherColor : _sliceColors[index % _sliceColors.length];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 16),
            widget.statsAsync.when(
              data: (data) {
                if (data.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('今天暂无使用记录'),
                    ),
                  );
                }
                final entries = _topEntries(data);
                final total = data.values.fold(0, (s, v) => s + v);
                final active =
                    (touchedIndex >= 0 && touchedIndex < entries.length)
                        ? entries[touchedIndex]
                        : null;

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 环形图：上图下图例，不再和 150px 图例挤在一行
                    Center(
                      child: SizedBox(
                        width: 176,
                        height: 176,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            PieChart(
                              PieChartData(
                                pieTouchData: PieTouchData(
                                  touchCallback: (event, response) {
                                    setState(() {
                                      touchedIndex = response?.touchedSection
                                              ?.touchedSectionIndex ??
                                          -1;
                                    });
                                  },
                                ),
                                sectionsSpace: 3,
                                centerSpaceRadius: 58,
                                borderData: FlBorderData(show: false),
                                sections: List.generate(entries.length, (i) {
                                  final isTouched = i == touchedIndex;
                                  return PieChartSectionData(
                                    color: _colorOf(i, entries[i].key),
                                    value: entries[i].value.toDouble(),
                                    // 扇区里不再塞百分比小字，信息交给中心和图例
                                    showTitle: false,
                                    radius: isTouched ? 50 : 44,
                                  );
                                }),
                              ),
                            ),
                            // 圆环中心：默认总时长，点中某块时切换为该块
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 36),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    (active?.value ?? total)
                                        .formatDurationShort(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        theme.textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      color: theme.colorScheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    active?.key ?? '今日总计',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.onSurface
                                          .withValues(alpha: 0.45),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    // 图例：两列网格，名字和时长都不再被 Spacer 推到两端
                    ..._buildLegend(theme, entries, total),
                  ],
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, st) => SizedBox(
                height: 120,
                child: Center(
                  child: Text(
                    '加载失败',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 单列图例：色点 + 应用名 + 使用时长 + 占比。
  ///
  /// 改成单列是因为要放下「时长」这一列。两列并排时每格只有约 130px，
  /// 塞进「哔哩哔哩 1小时12分 38%」必然截断；单列后每行占满卡片宽度，
  /// 名字再长也有位置。
  List<Widget> _buildLegend(
    ThemeData theme,
    List<MapEntry<String, int>> entries,
    int total,
  ) {
    final rows = <Widget>[];
    for (var i = 0; i < entries.length; i++) {
      rows.add(_legendItem(theme, entries, i, total));
      if (i != entries.length - 1) rows.add(const SizedBox(height: 10));
    }
    return rows;
  }

  /// 单个图例项：色点 + 名称 + 使用时长 + 占比。
  Widget _legendItem(
    ThemeData theme,
    List<MapEntry<String, int>> entries,
    int index,
    int total,
  ) {
    final entry = entries[index];
    final pct = total == 0 ? 0 : (entry.value / total * 100).round();
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: _colorOf(index, entry.key),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            entry.key,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 8),
        // 具体时长——用户要看的就是这个，光有百分比说明不了「用了多久」
        Text(
          entry.value.formatDurationShort(),
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 11,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 34,
          child: Text(
            '$pct%',
            textAlign: TextAlign.right,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.75),
            ),
          ),
        ),
      ],
    );
  }
}

// 周/月切换
class _RangeToggle extends StatelessWidget {
  final StatsRange selected;
  final ValueChanged<StatsRange> onChanged;

  const _RangeToggle({required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          _ToggleBtn(
            label: '周',
            selected: selected == StatsRange.week,
            onTap: () => onChanged(StatsRange.week),
          ),
          _ToggleBtn(
            label: '月',
            selected: selected == StatsRange.month,
            onTap: () => onChanged(StatsRange.month),
          ),
        ],
      ),
    );
  }
}

class _ToggleBtn extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ToggleBtn({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? theme.colorScheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected
                ? Colors.white
                : theme.colorScheme.onSurface.withValues(alpha: 0.5),
          ),
        ),
      ),
    );
  }
}

