import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';

/// 回归测试：固化标签（autoTagRecords）必须只作用于 UsageStats 轨道。
///
/// 固化是「日常习惯」规则（该包名下次自动打上此标签），如果把它贴到
/// 无障碍服务产生的目标监控记录上，目标报告的专注度会混入用户从未
/// 打过的标签，破坏「两条数据轨相互隔离」的核心设计。
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  final day = DateTime(2026, 10, 24);
  DateTime at(int hour) => DateTime(day.year, day.month, day.day, hour);

  Future<int> insertRecord({
    required String packageName,
    required DateTime start,
    required int durationMin,
    int? goalId,
  }) {
    final startMs = start.millisecondsSinceEpoch;
    return db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: packageName,
            appName: packageName,
            startTime: startMs,
            endTime: startMs + durationMin * 60000,
            duration: durationMin * 60000,
            date: day,
            goalId: Value(goalId),
          ),
        );
  }

  Future<int> insertEffectiveLabel() {
    return db.insertLabel(
      UserLabelsCompanion.insert(
        name: '学习',
        emoji: '📚',
        color: 0xFF6C63FF,
        isEffective: Value(true),
      ),
    );
  }

  test('autoTagRecords 给 UsageStats 记录打标签，跳过目标监控记录', () async {
    final labelId = await insertEffectiveLabel();
    await db.pinLabel('com.example.study', labelId);

    // 同一包名两条记录：一条日常轨道，一条目标监控轨道
    final usageRecordId = await insertRecord(
      packageName: 'com.example.study',
      start: at(9),
      durationMin: 30,
    );
    await insertRecord(
      packageName: 'com.example.study',
      start: at(14),
      durationMin: 20,
      goalId: 1,
    );

    final tagged = await db.autoTagRecords(day);

    expect(tagged, 1, reason: '只有 UsageStats 轨道的那条该被打标签');
    final usageLabels = await db.getLabelsByRecord(usageRecordId);
    expect(usageLabels.map((m) => m.labelId), [labelId]);
  });

  test('目标监控记录保持无标签，不影响目标报告口径', () async {
    final labelId = await insertEffectiveLabel();
    await db.pinLabel('com.example.study', labelId);

    final goalRecordId = await insertRecord(
      packageName: 'com.example.study',
      start: at(14),
      durationMin: 20,
      goalId: 1,
    );

    await db.autoTagRecords(day);

    final goalLabels = await db.getLabelsByRecord(goalRecordId);
    expect(goalLabels, isEmpty,
        reason: '目标轨道的记录不能被固化规则自动打标签');
  });

  test('目标趋势的完成数只认用户自评，不自评「没完成」的不计入', () async {
    final goalId = await db.createGoal(title: '自测', plannedDuration: 30);
    // 用户结束但自评「没完成」
    await db.completeGoal(goalId, completed: false);

    final trend = await db.getGoalStatsTrend(days: 30);
    final totalCompleted =
        trend.fold<int>(0, (sum, d) => sum + d['completedCount'] as int);
    expect(totalCompleted, 0,
        reason: 'status=completed 但 completed=false 的目标不能算「完成」');
  });
}
