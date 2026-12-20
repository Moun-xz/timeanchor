import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';

void main() {
  late AppDatabase db;
  final now = DateTime.now();
  final midnight = DateTime(now.year, now.month, now.day - 1);
  const minute = 60000;

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<int> addGoal({String status = 'completed'}) async {
    final start = midnight.subtract(const Duration(hours: 2));
    return db.into(db.goals).insert(GoalsCompanion.insert(
          title: '实验',
          status: status,
          plannedDuration: 180,
          startTime: start.millisecondsSinceEpoch,
          endTime: Value(
              midnight.add(const Duration(hours: 1)).millisecondsSinceEpoch),
          createdAt: start,
        ));
  }

  Future<int> record(int? goal,
      {String? label, int minutesBefore = 10, int minutes = 25}) async {
    final start = midnight.subtract(Duration(minutes: minutesBefore));
    final id = await db.insertRecord(AppUsageRecordsCompanion.insert(
      packageName: 'example',
      appName: '测试',
      goalId: Value(goal),
      startTime: start.millisecondsSinceEpoch,
      endTime: start.millisecondsSinceEpoch + minutes * minute,
      duration: minutes * minute,
      date: DateTime(start.year, start.month, start.day),
    ));
    if (label != null) {
      final target =
          (await db.getAllLabels()).singleWhere((l) => l.name == label);
      await db.tagRecords(recordIds: [id], labelId: target.id);
    }
    return id;
  }

  test('跨小时、午夜的片段按实际时长拆分，时间窗只包含指定的自然日', () async {
    final goal = await addGoal();
    await record(goal, label: '娱乐');
    expect(await db.getDistractionHeatmap(),
        {'23-24': 10 * minute, '0-1': 15 * minute});
    expect(await db.getDistractionHeatmap(days: 2), {'0-1': 15 * minute});
    expect(await db.getDistractionHeatmap(days: 1), isEmpty);
    expect(await db.getDistractionByDayOfWeek(), {
      midnight.subtract(const Duration(hours: 1)).weekday: 10 * minute,
      midnight.weekday: 15 * minute,
    });
  });

  test('未标注、休息、其他、有效、日常轨与取消目标均不计入分心', () async {
    final goal = await addGoal();
    await record(goal);
    expect((await db.getGoalStats(goal))['labeled'], 0);
    await record(goal, label: '休息');
    await record(goal, label: '其他');
    await record(goal, label: '学习');
    await record(null, label: '购物');
    await record(await addGoal(status: 'cancelled'), label: '购物');
    expect((await db.getGoalStats(goal))['labeled'], 3);
    expect(await db.getDistractionHeatmap(), isEmpty);
    expect(await db.getDistractionByDayOfWeek(), isEmpty);
  });

  test('清除数据不留标注规则、模板和会被旧写入复用的目标 ID', () async {
    final old = await addGoal();
    await record(old, label: '娱乐');
    await db.pinLabel('example', (await db.getAllLabels()).first.id);
    await db.createGoalTemplate(title: '实验', plannedDuration: 30);
    await db.clearAllData();
    expect(await db.getAllPinnedLabels(), isEmpty);
    expect(await db.getAllGoalTemplates(), isEmpty);
    expect(await db.getAllRecords(), isEmpty);
    expect(await db.getAllLabels(), isNotEmpty);
    expect(await addGoal(), isNot(old));
  });
}
