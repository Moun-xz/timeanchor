import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart';
import '../database/app_database.dart';
import '../utils/app_logger.dart';
import '../utils/day_range.dart';
import 'app_category.dart';

class AppUsageTotal {
  const AppUsageTotal({
    required this.packageName,
    required this.appName,
    required this.durationMs,
    required this.category,
  });

  final String packageName;
  final String appName;
  final int durationMs;
  final String category;
}

/// 一次重建中被刻意排除、但系统屏幕时间会计入的时长明细。
///
/// 产品的口径是「真实使用」：桌面、锁屏、系统界面/键盘、本应用和 <500ms
/// 的碎片都不算。系统统计（设置里的屏幕时间）把这些全算进去，所以用户
/// 拿着两个数字对比时总觉得「我们少了很多」。把差额逐项摆出来，
/// 「对不上」就从疑点变成可解释的口径差。
class UsageExcludedSummary {
  const UsageExcludedSummary({
    this.lockscreenMs = 0,
    this.launcherMs = 0,
    this.overlayMs = 0,
    this.selfMs = 0,
    this.fragmentMs = 0,
  });

  factory UsageExcludedSummary.fromMap(Object? raw) {
    if (raw is! Map) return const UsageExcludedSummary();
    int ms(Object? v) => (v is num) ? v.toInt() : 0;
    return UsageExcludedSummary(
      lockscreenMs: ms(raw['lockscreenMs']),
      launcherMs: ms(raw['launcherMs']),
      overlayMs: ms(raw['overlayMs']),
      selfMs: ms(raw['selfMs']),
      fragmentMs: ms(raw['fragmentMs']),
    );
  }

  /// 锁屏可见（时钟/通知，亮屏部分；MIUI 的「锁屏」分类同口径）
  final int lockscreenMs;

  /// 桌面 / 负一屏（用户停在系统界面上的时间）
  final int launcherMs;

  /// 系统界面、键盘、通知面板等覆盖层
  final int overlayMs;

  /// 本应用自身
  final int selfMs;

  /// <500ms 的微小碎片（计入会虚增数字，刻意丢弃）
  final int fragmentMs;

  int get totalMs =>
      lockscreenMs + launcherMs + overlayMs + selfMs + fragmentMs;
}

/// 原生会话还原的一次完整结果：可用会话 + 排除时长明细。
class UsageSessionQuery {
  const UsageSessionQuery({
    required this.sessions,
    required this.excluded,
  });

  final List<Map<String, dynamic>> sessions;
  final UsageExcludedSummary excluded;
}

// 通过 MethodChannel 调用 Android 原生 UsageStats API
class UsageStatsService {
  static const _channel = MethodChannel('com.looksee.app/usage_stats');

  // 检查权限
  Future<bool> hasPermission() async {
    try {
      final result = await _channel.invokeMethod('hasPermission') ?? false;
      AppLogger.debug('hasPermission() returned: $result', 'UsageStatsService');
      return result;
    } catch (e) {
      AppLogger.error('hasPermission() error', e, null, 'UsageStatsService');
      return false;
    }
  }

  // 跳转系统设置页面请求权限
  Future<void> requestPermission() async {
    await _channel.invokeMethod('requestPermission');
  }

  /// 获取指定时间范围内的 App 使用汇总。
  ///
  /// 注意：返回的 `totalTimeInForeground` 是 **`INTERVAL_DAILY` 按天对齐后
  /// 该应用当天的累计前台时长**，不是"查询区间内的时长"。查询 19:30–20:00
  /// 得到的依然是今天 00:00 起的累计值。
  ///
  /// 因此**不要**用它做增量追加——同一应用只要再被使用一次，
  /// `lastTimeUsed` 和累计值都会变，去重键失效，就会把一整天的时间层层叠加，
  /// 数字越同步越大。需要落库或做时间轴时请用 [queryUsageSessions]。
  Future<List<Map<String, dynamic>>> queryUsageStats({
    required DateTime from,
    required DateTime to,
  }) async {
    try {
      AppLogger.debug(
          'queryUsageStats: from=$from, to=$to', 'UsageStatsService');

      // 使用 dynamic 接收，避免类型检查
      final dynamic result = await _channel.invokeMethod('queryUsageStats', {
        'fromTime': from.millisecondsSinceEpoch,
        'toTime': to.millisecondsSinceEpoch,
      });

      AppLogger.debug(
          'Raw result type: ${result.runtimeType}', 'UsageStatsService');

      if (result == null) {
        AppLogger.debug('queryUsageStats returned null', 'UsageStatsService');
        return [];
      }

      if (result is! List) {
        AppLogger.error('Expected List but got ${result.runtimeType}', null,
            null, 'UsageStatsService');
        return [];
      }

      final data = <Map<String, dynamic>>[];
      for (int i = 0; i < result.length; i++) {
        try {
          final item = result[i];
          if (item is Map) {
            final map = <String, dynamic>{};
            item.forEach((key, value) {
              map['$key'] = value;
            });
            data.add(map);
          }
        } catch (e) {
          AppLogger.warning(
              'Failed to convert item $i: $e', 'UsageStatsService');
        }
      }

      AppLogger.debug(
          'queryUsageStats returned ${data.length} items', 'UsageStatsService');
      return data;
    } catch (e, st) {
      AppLogger.error('queryUsageStats error', e, st, 'UsageStatsService');
      rethrow;
    }
  }

  /// 获取某一天由系统前台事件还原出的 App 总时长。
  ///
  /// ⚠️ 这里不再使用 `queryUsageStats(INTERVAL_DAILY).totalTimeInForeground`。
  /// 那个值是「当前日桶的累计值」，在多数 ROM 上查询历史日期时仍会返回
  /// **今天的日桶**，于是 10/20 的页面会显示 10/21 早上刚用的 15 分钟；
  /// 部分 ROM 还会同时返回昨天和今天的桶，直接相加又会翻倍。
  ///
  /// 前台事件流没有这个问题：每段会话都带真实的起止时间，查询哪一天就
  /// 只还原哪一天。时间轴、统计、AI 上下文因此共用同一份数字。
  Future<List<AppUsageTotal>> queryDailyAppTotals(DateTime date) async {
    final dayStart = startOfDay(date);
    final dayEnd = startOfNextDay(date);
    final now = DateTime.now();
    final to = dayEnd.isAfter(now) ? now : dayEnd;
    if (!to.isAfter(dayStart)) return const [];

    final sessions = await queryUsageSessions(from: dayStart, to: to);
    return aggregateSessions(
      sessions,
      dayStart: dayStart,
      dayEnd: to,
    );
  }

  /// 把原生侧还原出的前台会话聚合成某一天的 App 总量。
  ///
  /// 以 `[startTime, endTime)` 重新计算时长，而不是相信会话里自带的
  /// `duration`：跨天会话会被裁到当天，原生返回的 duration 是裁剪前的值，
  /// 直接相加会把昨天/明天的部分也算进今天。
  static List<AppUsageTotal> aggregateSessions(
    List<Map<String, dynamic>> sessions, {
    required DateTime dayStart,
    required DateTime dayEnd,
  }) {
    final startMs = dayStart.millisecondsSinceEpoch;
    final endMs = dayEnd.millisecondsSinceEpoch;
    if (endMs <= startMs) return const [];

    final byPackage = <String, AppUsageTotal>{};
    final seen = <String>{};

    for (final row in sessions) {
      final pkg = row['packageName'] as String? ?? '';
      if (pkg.isEmpty || isNoisePackage(pkg)) continue;

      final rawStart = (row['startTime'] as num?)?.toInt() ?? 0;
      final rawEnd = (row['endTime'] as num?)?.toInt() ?? 0;
      if (rawStart <= 0 || rawEnd <= rawStart) continue;

      // 只保留落在当天范围内的部分，左闭右开。
      final start = rawStart < startMs ? startMs : rawStart;
      final end = rawEnd > endMs ? endMs : rawEnd;
      if (end <= start) continue;

      // 原生侧理论上不会重复，但事件流在极端情况下可能重复下发同一条
      // RESUMED/PAUSED；去重后再累加，避免同一段时间算两次。
      final key = '$pkg::$start::$end';
      if (!seen.add(key)) continue;

      final appName = row['appName'] as String? ?? pkg;
      final previous = byPackage[pkg];
      final duration = end - start;
      byPackage[pkg] = AppUsageTotal(
        packageName: pkg,
        appName: appName,
        durationMs: (previous?.durationMs ?? 0) + duration,
        category: AppCategory.classify(pkg),
      );
    }

    final result = byPackage.values.toList()
      ..sort((a, b) => b.durationMs.compareTo(a.durationMs));
    return result;
  }

  /// 系统弹层、输入法、桌面等不应作为“使用过的应用”展示。
  static bool isNoisePackage(String packageName) {
    const exact = {
      'android',
      'com.android.systemui',
      'com.android.permissioncontroller',
      'com.google.android.permissioncontroller',
      'com.android.packageinstaller',
      'com.looksee.app',
      'com.miui.home',
      'com.miui.personalassistant',
      'com.huawei.android.launcher',
      'com.oppo.launcher',
      'com.oneplus.launcher',
      'com.vivo.launcher',
      'com.sec.android.app.launcher',
    };
    if (exact.contains(packageName)) return true;
    final lower = packageName.toLowerCase();
    return lower.contains('launcher') ||
        lower.contains('inputmethod') ||
        lower.contains('keyboard') ||
        lower.contains('webview');
  }

  // ============ 事件流：还原真实前台会话 ============

  /// 拉取 [from, to] 区间内、由原生侧配对好的前台会话。
  /// 每项形如 {packageName, appName, startTime, endTime, duration(ms)}。
  ///
  /// 与 [queryUsageStats] 的区别：那个返回的是"当天累计的前台时长"，只能用来
  /// 看总量；这个是逐段会话，起止时间真实，可重建时间轴，也不会把同一天的时间
  /// 反复叠加。
  /// 查询 [from, to) 的前台会话，附带你被刻意排除的时长明细（见
  /// [UsageExcludedSummary]）。原生侧一次事件流遍历同时产出两者。
  Future<UsageSessionQuery> queryUsageSessionsDetailed({
    required DateTime from,
    required DateTime to,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('queryUsageSessions', {
        'fromTime': from.millisecondsSinceEpoch,
        'toTime': to.millisecondsSinceEpoch,
      });

      // 新版原生返回 {"sessions": [...], "excluded": {...}}；
      // 旧版原生直接返回 List（无排除明细）——按形状兼容解析。
      Object? sessionList;
      Object? excludedRaw;
      if (result is Map) {
        sessionList = result['sessions'];
        excludedRaw = result['excluded'];
      } else if (result is List) {
        sessionList = result;
      }
      if (sessionList is! List) {
        return UsageSessionQuery(
          sessions: const [],
          excluded: const UsageExcludedSummary(),
        );
      }

      final data = <Map<String, dynamic>>[];
      for (final item in sessionList) {
        if (item is Map) {
          final map = <String, dynamic>{};
          item.forEach((key, value) => map['$key'] = value);
          data.add(map);
        }
      }
      AppLogger.debug(
        'queryUsageSessions returned ${data.length} sessions',
        'UsageStatsService',
      );
      return UsageSessionQuery(
        sessions: data,
        excluded: UsageExcludedSummary.fromMap(excludedRaw),
      );
    } catch (e, st) {
      AppLogger.error('queryUsageSessions error', e, st, 'UsageStatsService');
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> queryUsageSessions({
    required DateTime from,
    required DateTime to,
  }) async {
    final query = await queryUsageSessionsDetailed(from: from, to: to);
    return query.sessions;
  }

  /// 把会话转换成落库记录：**一段会话一条记录**，不做合并。
  ///
  /// 之所以不按包名合并：合并后每应用只剩一条跨越全天的长条，时间轴就失去了
  /// 意义。逐段落库既能被统计页按应用求和得到正确总量，也能让时间轴画出真实
  /// 的使用片段。
  ///
  /// 丢弃不足 [minDurationMs] 的碎片（快速切换 App 产生的秒级会话），
  /// 并把越界的时间戳夹回 [date] 当天。
  List<AppUsageRecordsCompanion> convertSessionsToRecords(
    List<Map<String, dynamic>> sessions,
    DateTime date, {
    int minDurationMs = 500,
    Set<String> excludedPackages = const {},
  }) {
    final dayStart = startOfDay(date);
    final dayEnd = startOfNextDay(date);
    final dayStartMs = dayStart.millisecondsSinceEpoch;
    final dayEndMs = dayEnd.millisecondsSinceEpoch;

    final records = <AppUsageRecordsCompanion>[];

    for (final s in sessions) {
      final pkg = s['packageName'] as String? ?? '';
      if (pkg.isEmpty ||
          excludedPackages.contains(pkg) ||
          isNoisePackage(pkg)) {
        continue;
      }

      final rawStart = (s['startTime'] as num?)?.toInt() ?? 0;
      final rawEnd = (s['endTime'] as num?)?.toInt() ?? 0;
      if (rawStart <= 0 || rawEnd <= rawStart) continue;
      final start = rawStart < dayStartMs ? dayStartMs : rawStart;
      // 跨天会话裁到当天最后一毫秒，避免时间轴/概览显示成次日 00:00。
      // 1ms 对时长统计没有影响，但能让「使用时段」显示 23:59 而不是 00:00。
      var end = rawEnd > dayEndMs ? dayEndMs : rawEnd;
      if (end >= dayEndMs) end = dayEndMs - 1;
      if (end <= start) continue;
      if (end - start < minDurationMs) continue;

      records.add(AppUsageRecordsCompanion.insert(
        packageName: pkg,
        appName: s['appName'] as String? ?? '未知应用',
        appCategory: Value(AppCategory.classify(pkg)),
        startTime: start,
        endTime: end,
        duration: end - start,
        date: dayStart,
        launchCount: const Value(1),
      ));
    }

    records.sort((a, b) => a.startTime.value.compareTo(b.startTime.value));
    return records;
  }
}

/// 每天最近一次重建时统计到的「被排除时长」明细，按「当天零点」为键。
///
/// 只有真正跑过重建的日期才有条目：自动同步只覆盖今天，手动同步覆盖
/// 最近 7 天。概览卡用它把「我们 vs 系统统计」的差额摆到明面上。
final usageExcludedSummaryProvider =
    StateProvider<Map<DateTime, UsageExcludedSummary>>((ref) => {});

/// 重建前的数据缩短守卫（纯函数，可单测）。
///
/// 事件流是只增不减的：健康的重建结果要么与库里一致，要么更多。如果
/// **已完结会话**的总时长反而明显变少，说明这次 ROM 返回的事件流被裁剪/
/// 节流了（MIUI/HyperOS 常见）——拿残缺数据清库会把好数据覆盖掉，表现
/// 就是用户反馈的「开启权限同步到了使用时间，刷新之后又消失」。注意
/// 「新事件到来」不能排除旧事件同时被裁剪，所以判定不看记录条数，
/// 只看判定集内每个会话的时长变化。
///
/// [lastSyncMs] 是该天**上次成功写入**的时间（daily_stats.updatedAt）。
/// 判定只比较在上次写入时就已经完结的会话（end 早于 lastSyncMs -
/// [tailWindowMs]）：事件流前缀稳定，这些会话在两次确定性还原中必然
/// 完全一致，丢失即为真丢失。上次写入后仍「进行中」的尾部会话会被
/// 锁屏拆分/自然推进，参与判定会把正常重组误判为丢失。没有上次写入
/// 时间（首次同步）时无从判定，一律放行。
///
/// 同键（包名|开始时间）多条记录取最大时长而非求和：确定性还原不会
/// 产生同键会话，同键多条只可能是历史版本的重复插入，取最大等价于
/// 按「正确的那一条」比对，让这类脏数据能被正常重建自愈而不是永久卡死。
bool wouldLoseUsageData(
  List<AppUsageRecord> existing,
  List<AppUsageRecordsCompanion> incoming, {
  required int lastSyncMs,
  int toleranceMs = 60 * 1000,
  int tailWindowMs = 90 * 1000,
}) {
  if (lastSyncMs <= 0) return false;

  final judgmentCutoff = lastSyncMs - tailWindowMs;
  // 会话还原是确定性的：同一事件流还原出的会话起点不变，
  // 「包名|开始时间」可作稳定键。
  final existingByKey = <String, int>{};
  for (final r in existing) {
    if (r.endTime >= judgmentCutoff) continue;
    final key = '${r.packageName}|${r.startTime}';
    final dur = r.duration;
    final prev = existingByKey[key];
    existingByKey[key] = prev == null || dur > prev ? dur : prev;
  }
  if (existingByKey.isEmpty) return false;

  final incomingByKey = <String, int>{};
  for (final r in incoming) {
    if (r.endTime.value >= judgmentCutoff) continue;
    final key = '${r.packageName.value}|${r.startTime.value}';
    final dur = r.endTime.value - r.startTime.value;
    final prev = incomingByKey[key];
    incomingByKey[key] = prev == null || dur > prev ? dur : prev;
  }

  var lost = 0;
  existingByKey.forEach((key, dur) {
    final kept = incomingByKey[key] ?? 0;
    if (kept < dur) lost += dur - kept;
  });
  return lost > toleranceMs;
}

final usageStatsServiceProvider = Provider<UsageStatsService>((ref) {
  return UsageStatsService();
});
