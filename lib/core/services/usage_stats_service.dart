import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart';
import '../database/app_database.dart';
import '../utils/app_logger.dart';
import 'app_category.dart';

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

  // 获取指定时间范围内的 App 使用数据
  Future<List<Map<String, dynamic>>> queryUsageStats({
    required DateTime from,
    required DateTime to,
  }) async {
    try {
      AppLogger.debug('queryUsageStats: from=$from, to=$to', 'UsageStatsService');

      // 使用 dynamic 接收，避免类型检查
      final dynamic result = await _channel.invokeMethod('queryUsageStats', {
        'fromTime': from.millisecondsSinceEpoch,
        'toTime': to.millisecondsSinceEpoch,
      });

      AppLogger.debug('Raw result type: ${result.runtimeType}', 'UsageStatsService');

      if (result == null) {
        AppLogger.debug('queryUsageStats returned null', 'UsageStatsService');
        return [];
      }

      if (result is! List) {
        AppLogger.error('Expected List but got ${result.runtimeType}', null, null, 'UsageStatsService');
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
          AppLogger.warning('Failed to convert item $i: $e', 'UsageStatsService');
        }
      }

      AppLogger.debug('queryUsageStats returned ${data.length} items', 'UsageStatsService');
      return data;
    } catch (e, st) {
      AppLogger.error('queryUsageStats error', e, st, 'UsageStatsService');
      return [];
    }
  }

  // 将原始数据转换为数据库记录格式
  List<AppUsageRecordsCompanion> convertToRecords(
    List<Map<String, dynamic>> rawData,
    DateTime date,
  ) {
    // ✅ 使用传入的 date 参数，而不是硬编码"今天"
    final startOfDay = DateTime(date.year, date.month, date.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));
    
    final validRecords = <AppUsageRecordsCompanion>[];

    for (final item in rawData) {
      // 过滤1分钟以下的记录
      if ((item['totalTimeInForeground'] as int? ?? 0) <= 60000) continue;

      final lastTimeUsed = item['lastTimeUsed'] as int? ?? 0;
      final duration = item['totalTimeInForeground'] as int? ?? 0;
      final launchCount = item['launchCount'] as int? ?? 0;

      // lastTimeUsed 是最后一次使用的时间戳
      // 由于我们不知道确切的 startTime，使用保守估计：
      // startTime = lastTimeUsed - duration，但不能超出当天范围
      final estimatedStartTime = lastTimeUsed - duration;
      final dayStartMs = startOfDay.millisecondsSinceEpoch.toInt();
      final dayEndMs = endOfDay.millisecondsSinceEpoch.toInt();

      // 确保时间在当天范围内
      final startTime = estimatedStartTime < dayStartMs ? dayStartMs : estimatedStartTime;
      final endTime = lastTimeUsed > dayEndMs ? dayEndMs : lastTimeUsed;

      // 检查时间是否有效（startTime 必须 <= endTime）
      if (startTime >= endTime) {
        AppLogger.warning('Skipping invalid record: pkg=${item['packageName']}, startTime=$startTime, endTime=$endTime', 'UsageStatsService');
        continue;
      }

      AppLogger.debug(
        'Converting: pkg=${item['packageName']}, '
        'duration=${duration}ms (${duration ~/ 60000}min), '
        'launchCount=$launchCount',
        'UsageStatsService',
      );

      validRecords.add(AppUsageRecordsCompanion.insert(
        packageName: item['packageName'] as String? ?? '',
        appName: item['appName'] as String? ?? '未知应用',
        appCategory: Value(AppCategory.classify(item['packageName'] as String? ?? '')),
        startTime: startTime,
        endTime: endTime,
        duration: duration,
        date: DateTime(date.year, date.month, date.day),
        launchCount: Value(launchCount),
      ));
    }

    return validRecords;
  }
}

final usageStatsServiceProvider = Provider<UsageStatsService>((ref) {
  return UsageStatsService();
});
