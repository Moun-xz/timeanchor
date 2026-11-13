import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';

/// 孤儿目标兜底的单测。
///
/// 目标没有暂停语义，用户忘了点「结束」时目标会永远 active：
/// 卡片计时封顶停走、无障碍服务继续往它写记录。启动维护用
/// autoEndStaleGoals 把超过 24 小时的 active 目标收尾为 cancelled。
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<int> insertGoalAt(DateTime start) {
    return db.into(db.goals).insert(
          GoalsCompanion.insert(
            title: '测试目标',
            plannedDuration: 30,
            startTime: start.millisecondsSinceEpoch,
            status: 'active',
            createdAt: start,
          ),
        );
  }

  test('超过 24 小时的 active 目标被收尾为 cancelled', () async {
    final oldStart = DateTime.now().subtract(const Duration(hours: 30));
    final goalId = await insertGoalAt(oldStart);

    final ended = await db.autoEndStaleGoals();

    expect(ended, 1);
    final goal = await db.getGoalById(goalId);
    expect(goal!.status, 'cancelled');
    expect(goal.endTime, isNotNull);
    expect(goal.actualDuration, isNotNull);
    expect(goal.userNote, contains('自动收尾'));
  });

  test('24 小时内的 active 目标不受影响', () async {
    final recentStart = DateTime.now().subtract(const Duration(hours: 2));
    final goalId = await insertGoalAt(recentStart);

    final ended = await db.autoEndStaleGoals();

    expect(ended, 0);
    final goal = await db.getGoalById(goalId);
    expect(goal!.status, 'active');
    expect(goal.endTime, isNull);
  });

  test('已结束的目标不会被重复收尾，用户备注保留不覆盖', () async {
    final oldStart = DateTime.now().subtract(const Duration(hours: 30));
    final goalId = await insertGoalAt(oldStart);
    // 用户本来就有备注：自动收尾不能覆盖
    await (db.update(db.goals)..where((t) => t.id.equals(goalId))).write(
      GoalsCompanion(userNote: const Value('我自己的备注')),
    );

    await db.autoEndStaleGoals();
    final goal = await db.getGoalById(goalId);
    expect(goal!.userNote, '我自己的备注');
  });

  test('cancelled 不进趋势完成口径', () async {
    final oldStart = DateTime.now().subtract(const Duration(hours: 30));
    await insertGoalAt(oldStart);
    await db.autoEndStaleGoals();

    final trend = await db.getGoalStatsTrend(days: 30);
    final totalCompleted =
        trend.fold<int>(0, (sum, d) => sum + d['completedCount'] as int);
    expect(totalCompleted, 0, reason: '自动收尾的目标不能算「完成」');
  });
}
