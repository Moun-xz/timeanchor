import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('每日汇总只统计 UsageStats 轨道，不重复累加目标记录', () async {
    final date = DateTime(2026, 10, 21);
    final start = date.millisecondsSinceEpoch;

    final goalId = await db.createGoal(
      title: '测试目标',
      plannedDuration: 30,
    );

    await db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: 'com.example.study',
            appName: '学习应用',
            startTime: start,
            endTime: start + 10 * 60 * 1000,
            duration: 10 * 60 * 1000,
            date: date,
          ),
        );

    // 同一时间段又被无障碍服务记录了一次。DailyStats 不能把两轨相加。
    await db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: 'com.example.study',
            appName: '学习应用',
            startTime: start,
            endTime: start + 10 * 60 * 1000,
            duration: 10 * 60 * 1000,
            date: date,
            goalId: Value(goalId),
          ),
        );

    await db.refreshDailyStat(date);
    final stat = await db.getDailyStat(date);

    expect(stat, isNotNull);
    expect(stat!.totalScreenTime, 10 * 60 * 1000);
    expect(stat.appCount, 1);
  });

  test('没有 UsageStats 记录时清除过期的每日汇总', () async {
    final date = DateTime(2026, 10, 21);
    await db.into(db.dailyStats).insert(
          DailyStatsCompanion.insert(
            date: date,
            totalScreenTime: 999,
            effectiveTime: 0,
            entertainTime: 0,
            unlabeledTime: 999,
            appCount: 1,
            updatedAt: date,
          ),
        );

    await db.refreshDailyStat(date);

    expect(await db.getDailyStat(date), isNull);
  });
}
