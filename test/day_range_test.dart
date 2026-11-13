import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/core/utils/day_range.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<int> insertRecord(DateTime date, {String pkg = 'com.example.app'}) {
    final start = startOfDay(date).millisecondsSinceEpoch;
    return db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: pkg,
            appName: pkg,
            startTime: start,
            endTime: start + 10 * 60 * 1000,
            duration: 10 * 60 * 1000,
            date: startOfDay(date),
          ),
        );
  }

  test('按天查询是左闭右开，不会把次日 00:00 的记录算进来', () async {
    final day = DateTime(2026, 10, 21);
    final next = DateTime(2026, 10, 22);

    await insertRecord(day, pkg: 'com.example.today');
    await insertRecord(next, pkg: 'com.example.tomorrow');

    final todayRecords = await db.getRecordsByDate(day);
    expect(todayRecords.map((r) => r.packageName), ['com.example.today']);

    final tomorrowRecords = await db.getRecordsByDate(next);
    expect(tomorrowRecords.map((r) => r.packageName), ['com.example.tomorrow']);
  });

  test('清空某天不会误删次日 00:00 的记录', () async {
    final day = DateTime(2026, 10, 21);
    final next = DateTime(2026, 10, 22);

    await insertRecord(day, pkg: 'com.example.today');
    await insertRecord(next, pkg: 'com.example.tomorrow');

    await db.clearUsageStatsRecordsForDate(day);

    expect(await db.getUsageStatsRecordsByDate(day), isEmpty);
    expect(await db.getUsageStatsRecordsByDate(next), hasLength(1));
  });

  test('标签映射和按标签统计不会跨到次日', () async {
    final day = DateTime(2026, 10, 21);
    final next = DateTime(2026, 10, 22);
    final todayId = await insertRecord(day, pkg: 'com.example.today');
    final tomorrowId = await insertRecord(next, pkg: 'com.example.tomorrow');

    final labelId = await db.insertLabel(
      UserLabelsCompanion.insert(
        name: '学习',
        emoji: '📚',
        color: 0xFF4A90D9,
      ),
    );
    await db.tagRecord(recordId: todayId, labelId: labelId);
    await db.tagRecord(recordId: tomorrowId, labelId: labelId);

    final mappings = await db.getAllLabelMappingsForDate(day);
    expect(mappings.map((m) => m.recordId), [todayId]);

    final durationByLabel = await db.getDurationByLabel(day);
    expect(
        durationByLabel.values.fold<int>(0, (a, b) => a + b), 10 * 60 * 1000);
  });

  test('每日汇总范围包含整段结束日', () async {
    final from = DateTime(2026, 10, 20);
    final to = DateTime(2026, 10, 21);

    for (final date in [from, to]) {
      await db.into(db.dailyStats).insert(
            DailyStatsCompanion.insert(
              date: date,
              totalScreenTime: 1000,
              effectiveTime: 0,
              entertainTime: 0,
              unlabeledTime: 1000,
              appCount: 1,
              updatedAt: date,
            ),
          );
    }

    final stats = await db.getDailyStatsRange(from, to);
    expect(stats, hasLength(2));
  });

  test('启动修复会清掉并发同步产生的完全重复记录', () async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 10);
    final end = start.add(const Duration(minutes: 20));

    for (var i = 0; i < 2; i++) {
      await db.into(db.appUsageRecords).insert(
            AppUsageRecordsCompanion.insert(
              packageName: 'com.example.duplicate',
              appName: '重复应用',
              startTime: start.millisecondsSinceEpoch,
              endTime: end.millisecondsSinceEpoch,
              duration: 20 * 60 * 1000,
              date: start,
            ),
          );
    }

    final removed = await db.repairUsageStatsRecords();
    expect(removed, 1);
    final rows = await db.getUsageStatsRecordsByDate(start);
    expect(rows, hasLength(1));
  });

  test('修复旧记录：date 归到 startTime 当天，duration 按起止时间重算', () async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 9);
    final wrongDate = DateTime(now.year, now.month, now.day - 1);

    final id = await db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: 'com.example.broken',
            appName: '旧记录',
            startTime: start.millisecondsSinceEpoch,
            endTime:
                start.add(const Duration(minutes: 25)).millisecondsSinceEpoch,
            // 旧版本错误：时长按累计值写成 2 小时。
            duration: 2 * 60 * 60 * 1000,
            date: wrongDate,
          ),
        );

    final repaired = await db.repairUsageStatsRecords();
    expect(repaired, 1);

    final rows = await db.getUsageStatsRecordsByDate(start);
    expect(rows, hasLength(1));
    expect(rows.single.id, id);
    expect(rows.single.duration, 25 * 60 * 1000);
    expect(rows.single.date, startOfDay(start));
  });

  group('oneMonthAgo 不会因为日号溢出而缩水', () {
    test('3 月 31 日回退到 2 月最后一天，而不是 3 月 3 日', () {
      expect(oneMonthAgo(DateTime(2026, 3, 31)), DateTime(2026, 2, 28));
      expect(oneMonthAgo(DateTime(2028, 3, 31)), DateTime(2028, 2, 29)); // 闰年
    });

    test('日号在上个月内合法时原样保留', () {
      expect(oneMonthAgo(DateTime(2026, 10, 29)), DateTime(2026, 9, 29));
      expect(oneMonthAgo(DateTime(2026, 3, 1)), DateTime(2026, 2, 1));
    });

    test('跨年回退到上一年 12 月', () {
      expect(oneMonthAgo(DateTime(2026, 1, 15)), DateTime(2025, 12, 15));
      expect(oneMonthAgo(DateTime(2026, 1, 31)), DateTime(2025, 12, 31));
    });

    test('回退结果永远早于当前时刻（不会出现未来日期）', () {
      for (var month = 1; month <= 12; month++) {
        for (final day in [1, 15, 28, 29, 30, 31]) {
          final now = DateTime(2026, month, day);
          if (now.month != month) continue; // 无效日期被 Dart 进位，跳过
          expect(oneMonthAgo(now).isBefore(now), isTrue,
              reason: 'input=$now');
        }
      }
    });
  });
}
