import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';
import '../accounts/profile.dart';
import '../database/app_database.dart';
import '../utils/app_logger.dart';
import 'accessibility_service.dart';

/// 启动维护：修复历史统计数据、清理脏记录。
///
/// 这里的三件事以前都挂在 `main()` 里、`runApp()` 之前同步 await，
/// 结果是冷启动先白屏若干秒才出界面，而且数据越多越久。现在改成：
///
/// 1. 只在首帧渲染完成后异步执行，绝不参与启动路径；
/// 2. 有节流，默认 [_interval] 内只跑一次，不是每次开 App 都重算；
/// 3. 只回溯最近 [lookbackDays] 天，不碰全量历史。
class MaintenanceService {
  MaintenanceService._();

  static String get _lastRunKey => Profile.key('startup_maintenance_at');
  // v2：上一版已经跑过 v1 修复，但并发同步产生的重复记录可能是在
  // v1 之后才写进去的，必须换 key 让新版本再执行一次“去重 + 修复”。
  static String get _repairKey => Profile.key('usage_record_repair_v2');
  static const Duration _interval = Duration(hours: 12);

  /// 启动维护只回看最近这么多天。
  /// 更早的数据如果需要重建，走「设置 → 重建统计数据」的全量入口。
  static const int lookbackDays = 7;

  /// 首帧维护（含 v2 去重）是否完成。
  ///
  /// 时间轴的同步也会在首帧后启动，两个写库流程不能并跑：
  /// 维护在删重复记录，同步在 clear/insert 今天，交错执行会再次写脏。
  /// 时间轴先 await 这个 future，再开始 rebuild。
  static final Completer<void> _readyCompleter = Completer<void>();
  static Future<void> get ready => _readyCompleter.future;

  /// 到期才执行；[force] 为 true 时忽略节流。
  static Future<void> runIfDue(
    AppDatabase db, {
    bool force = false,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // 一次性修复旧版本留下的 date/duration 错位。这个修复不能等 12 小时
      // 的节流：用户升级后第一眼看到的还是“选中历史日期、显示今天时长”。
      if (prefs.getBool(_repairKey) != true) {
        final repaired = await db.repairUsageStatsRecords(days: 30);
        await prefs.setBool(_repairKey, true);
        AppLogger.info('启动修复完成：$repaired 条使用记录', 'Maintenance');
      }

      // 孤儿目标兜底：不受节流限制，每次启动都检查。用户忘了点「结束」
      // 的目标超过 24 小时后自动收尾，否则卡片计时永远走下去，无障碍
      // 服务还会继续往它写记录。
      final ended = await db.autoEndStaleGoals();
      if (ended > 0) {
        // 收尾后如果已经没有任何进行中的目标，把无障碍服务的指向也
        // 清掉，避免服务继续往已结束的目标写记录。
        final stillActive = await db.getActiveGoal();
        if (stillActive == null) {
          await AccessibilityService.setActiveGoal(null);
        }
        AppLogger.info('自动结束 $ended 个超时目标', 'Maintenance');
      }

      final lastRun = prefs.getInt(_lastRunKey) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;

      if (!force && now - lastRun < _interval.inMilliseconds) {
        AppLogger.debug('启动维护未到期，跳过', 'Maintenance');
        return;
      }

      await db.cleanupDuplicateDailyStats();
      await db.cleanupInvalidUsageRecords();
      await db.refreshRecentDailyStats(days: lookbackDays);

      // 时间戳放在活儿干完之后写。原来先写后干：中途被杀（冷启动时很容易）
      // 就会留下一个「已经维护过」的假记录，脏数据要再等 12 小时才有机会清。
      // 三个任务都是幂等的，失败后下次启动重试一次不算负担。
      await prefs.setInt(_lastRunKey, now);

      AppLogger.info('启动维护完成', 'Maintenance');
    } catch (e, st) {
      AppLogger.error('启动维护失败', e, st, 'Maintenance');
    } finally {
      if (!_readyCompleter.isCompleted) {
        _readyCompleter.complete();
      }
    }
  }
}
