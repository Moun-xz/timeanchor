import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';

/// 目标趋势统计的单测。
///
/// 趋势图回答的是「每天完成了多少目标」，必须按**结束时间**归组
/// （与统计页完成率趋势同一口径），并按日期升序输出。
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertFinishedGoal({
    required DateTime start,
    required DateTime end,
    bool completed = true,
  }) {
    return db.into(db.goals).insert(
          GoalsCompanion.insert(
            title: '测试目标',
            plannedDuration: 30,
            startTime: start.millisecondsSinceEpoch,
            status: 'completed',
            createdAt: start,
            endTime: Value(end.millisecondsSinceEpoch),
            actualDuration: Value(30),
            completed: Value(completed),
          ),
        );
  }

  test('按完成日归组：昨天建今天完成的目标落在今天', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    // 昨天创建、今天 00:30 完成 → 按完成日应归入今天
    await insertFinishedGoal(
      start: yesterday.add(const Duration(hours: 22)),
      end: today.add(const Duration(minutes: 30)),
    );
    // 昨天完成 → 归入昨天
    await insertFinishedGoal(
      start: yesterday.add(const Duration(hours: 10)),
      end: yesterday.add(const Duration(hours: 18)),
    );

    final trend = await db.getGoalStatsTrend(days: 30);

    expect(trend.length, 2);
    // 升序：昨天在前，今天在后
    final first = trend[0]['date'] as DateTime;
    final second = trend[1]['date'] as DateTime;
    expect(first.isBefore(second), isTrue,
        reason: '趋势必须按日期升序，否则图会「时间倒流」');
    expect(first.day, yesterday.day);
    expect(second.day, today.day);
  });

  test('自评未完成的目标不进完成数，但时长照算', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    await insertFinishedGoal(
      start: today.add(const Duration(hours: 9)),
      end: today.add(const Duration(hours: 10)),
      completed: false,
    );

    final trend = await db.getGoalStatsTrend(days: 30);
    expect(trend.length, 1);
    expect(trend[0]['completedCount'], 0);
    expect(trend[0]['totalDuration'], 30,
        reason: '时间确实发生了，应该留在总时长里');
  });

  test('cancelled 目标不出现在趋势里', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // cancelled 但有 endTime（被替换/超时收尾的目标都有）
    await db.into(db.goals).insert(
          GoalsCompanion.insert(
            title: '被替换的目标',
            plannedDuration: 30,
            startTime: today.add(const Duration(hours: 8)).millisecondsSinceEpoch,
            status: 'cancelled',
            createdAt: today.add(const Duration(hours: 8)),
            endTime:
                Value(today.add(const Duration(hours: 9)).millisecondsSinceEpoch),
          ),
        );

    final trend = await db.getGoalStatsTrend(days: 30);
    expect(trend, isEmpty);
  });
}
