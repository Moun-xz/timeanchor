import 'package:shared_preferences/shared_preferences.dart';
import '../database/app_database.dart';
import '../utils/app_logger.dart';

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

  static const String _lastRunKey = 'startup_maintenance_at';
  static const Duration _interval = Duration(hours: 12);

  /// 启动维护只回看最近这么多天。
  /// 更早的数据如果需要重建，走「设置 → 重建统计数据」的全量入口。
  static const int lookbackDays = 7;

  /// 到期才执行；[force] 为 true 时忽略节流。
  static Future<void> runIfDue(
    AppDatabase db, {
    bool force = false,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastRun = prefs.getInt(_lastRunKey) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;

      if (!force && now - lastRun < _interval.inMilliseconds) {
        AppLogger.debug('启动维护未到期，跳过', 'Maintenance');
        return;
      }

      // 先写时间戳再干活：即使中途失败，也不会每次启动都重试拖慢
      await prefs.setInt(_lastRunKey, now);

      await db.cleanupDuplicateDailyStats();
      await db.cleanupInvalidUsageRecords();
      await db.refreshRecentDailyStats(days: lookbackDays);

      AppLogger.info('启动维护完成', 'Maintenance');
    } catch (e, st) {
      AppLogger.error('启动维护失败', e, st, 'Maintenance');
    }
  }
}
