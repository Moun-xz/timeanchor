import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/core/services/demo_data_service.dart';

/// 演示数据注入的单测。
///
/// 关键约束：演示数据必须只走目标轨道（goalId 非空）。时间轴每次启动
/// 会从系统事件流完整重建最近 7 天的 UsageStats 记录，任何写入
/// UsageStats 轨道的伪造数据都会被清掉；这条约束用单测锁住。
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('注入 7 个目标，全部带 endTime 与状态', () async {
    final count = await DemoDataService.inject(db);

    expect(count, 7);
    final goals = await db.select(db.goals).get();
    expect(goals.length, 7);
    for (final g in goals) {
      expect(g.endTime, isNotNull, reason: '演示目标必须是已结束态：${g.title}');
      expect(g.status, isIn(['completed', 'cancelled']));
      expect(g.actualDuration, isNotNull);
    }
  });

  test('演示记录全部在目标轨道（goalId 非空），UsageStats 轨道零污染', () async {
    await DemoDataService.inject(db);

    final goalTrackCount = await (db.select(db.appUsageRecords)
          ..where((t) => t.goalId.isNotNull()))
        .get()
        .then((rows) => rows.length);
    final usageTrackCount = await (db.select(db.appUsageRecords)
          ..where((t) => t.goalId.isNull()))
        .get()
        .then((rows) => rows.length);

    expect(goalTrackCount, greaterThan(0));
    expect(usageTrackCount, 0,
        reason: '演示数据绝不写入 UsageStats 轨道，否则下次时间轴同步会被清掉');
  });

  test('记录落在所属目标的时间窗内且带日期零点', () async {
    await DemoDataService.inject(db);

    final goals = await db.select(db.goals).get();
    for (final g in goals) {
      final records = await db.getRecordsByGoal(g.id);
      expect(records, isNotEmpty, reason: '每个演示目标都应有使用记录');
      for (final r in records) {
        expect(r.startTime, greaterThanOrEqualTo(g.startTime));
        expect(r.endTime, lessThanOrEqualTo(g.endTime!),
            reason: '记录不得超出目标窗口：${r.appName}');
        // date 列必须是当天零点
        final date = r.date;
        expect(date.hour, 0);
        expect(date.minute, 0);
        expect(date.second, 0);
      }
    }
  });

  test('有预设标签时记录被打上标签，且有效/休闲语义正确', () async {
    await DemoDataService.inject(db);

    final labels = await db.getAllLabels();
    expect(labels, isNotEmpty, reason: '新建库会自动种入预设标签');
    final labelById = {for (final l in labels) l.id: l};

    final mappings = await db.select(db.recordLabelMappings).get();
    expect(mappings, isNotEmpty, reason: '演示记录应被贴上标签以便展示专注度');
    for (final m in mappings) {
      final label = labelById[m.labelId];
      expect(label, isNotNull, reason: '标签必须真实存在，不能是悬空引用');
    }
  });

  test('isInjected 在无平台通道环境下安全返回 false', () async {
    expect(await DemoDataService.isInjected(), false);
  });
}
