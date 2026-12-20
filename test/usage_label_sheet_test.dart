import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/core/theme/app_theme.dart';
import 'package:time_anchor/core/widgets/usage_label_sheet.dart';
import 'package:time_anchor/features/goals/goal_report_page.dart';

void main() {
  late AppDatabase db;
  final day = DateTime(2026, 12, 1);
  final start = day.add(const Duration(hours: 9)).millisecondsSinceEpoch;
  AppUsageRecordsCompanion entry(int index, {int? goal}) =>
      AppUsageRecordsCompanion.insert(
        packageName: 'edu.example',
        appName: '学习助手',
        startTime: start + index * 90000,
        endTime: start + index * 90000 + 60000,
        duration: 60000,
        date: day,
        goalId: Value(goal),
      );

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });
  Future<void> closeTestDb(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    final done = db.close();
    await tester.pump(Duration.zero);
    await done;
  }

  for (final dark in [false, true]) {
    testWidgets('标签面板不透明、亮色标签可读，整段标注后可清除（dark=$dark）', (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(bottom: 20);
      addTearDown(tester.view.reset);
      await db.insertRecords([entry(0), entry(1)]);
      final rows = await db.getUsageStatsRecordsByDate(day);
      final ids = [for (final r in rows) r.id];
      final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
      final sheet = UsageLabelSheet(
        record:
            rows.first.copyWith(endTime: rows.last.endTime, duration: 120000),
        recordIds: ids,
        timelineStarts: [for (final r in rows) r.startTime],
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
              body: Builder(
                  builder: (context) => Center(
                        child: FilledButton(
                            onPressed: () => sheet.show(context),
                            child: const Text('打开')),
                      ))),
        ),
      ));
      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.pumpAndSettle();
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await tap('打开');
      final materials = tester
          .widgetList<Material>(find.ancestor(
              of: find.text('购物'), matching: find.byType(Material)))
          .toList();
      expect(materials.where((m) => m.color == theme.colorScheme.surface),
          isNotEmpty);
      final bg = materials.first.color!;
      expect(bg.a, 1.0);
      final fg = tester.widget<Text>(find.text('购物')).style!.color!;
      final ratio =
          (fg.computeLuminance() + .05) / (bg.computeLuminance() + .05);
      expect(ratio > 1 ? ratio : 1 / ratio, greaterThanOrEqualTo(4.5));
      await tap('自动标注此应用');
      await tap('学习');
      expect(find.byType(UsageLabelSheet), findsNothing);
      expect(await db.getAllLabelMappingsByRecordIds(ids), hasLength(2));
      expect((await db.getDailyStat(day))!.effectiveTime, 120000);
      expect(await db.getPinnedLabelId('edu.example'), isNotNull);
      await tap('打开');
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      await tap('清除本段标签并关闭自动标注');
      expect(await db.getAllLabelMappingsByRecordIds(ids), isEmpty);
      expect(await db.getPinnedLabelId('edu.example'), isNull);
      expect((await db.getDailyStat(day))!.effectiveTime, 0);
      expect(tester.takeException(), isNull);
      await closeTestDb(tester);
    });
  }

  testWidgets('小屏和大字号下目标标签可滚动，修改不影响全天自动标注', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final goal = await db.createGoal(title: '复习');
    await db.insertRecord(entry(0, goal: goal));
    await db.insertRecord(entry(1, goal: goal));
    final records = await db.getRecordsByGoal(goal);
    final ids = records.map((r) => r.id).toList();
    final label = (await db.getAllLabels()).first;
    await db.pinLabel('edu.example', label.id);
    await db.tagRecords(recordIds: [ids.first], labelId: label.id);
    await db.insertLabel(UserLabelsCompanion.insert(
        name: '很长的自定义标签也应该完整显示',
        emoji: '⭐',
        color: 0xFFFFFFFF,
        sortOrder: const Value(22)));
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.5)),
            child: child!),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () =>
                        UsageLabelSheet(record: records.first, recordIds: ids)
                            .show(context),
                    child: const Text('打开')))),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.textContaining('统一修改'), findsOneWidget);
    expect(find.text('自动标注此应用'), findsNothing);
    await tester.ensureVisible(find.text('清除标签'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除标签'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(await db.getAllLabelMappingsByRecordIds(ids), isEmpty);
    expect(await db.getPinnedLabelId('edu.example'), label.id);
    await closeTestDb(tester);
  });

  test('弹窗期间时间轴重建后正确定位新行，旧映射不会残留', () async {
    await db.insertRecords([entry(0), entry(1)]);
    addTearDown(db.close);
    final old = await db.getUsageStatsRecordsByDate(day);
    final ids = old.map((r) => r.id).toList();
    final labels = await db.getAllLabels();
    await db.tagRecords(recordIds: ids, labelId: labels.last.id);
    await db.clearUsageStatsRecordsForDate(day);
    await db.insertRecords([entry(0), entry(1)]);
    await db.setSegmentLabel(
        first: old.first,
        recordIds: ids,
        timelineStarts: old.map((r) => r.startTime).toList(),
        labelId: labels.first.id);
    expect(await db.getAllLabelMappingsByRecordIds(ids), isEmpty);
    expect((await db.getDailyStat(day))!.effectiveTime, 120000);
    await expectLater(
        db.setSegmentLabel(
            first: old.first,
            recordIds: ids,
            timelineStarts: [start, start + 1],
            labelId: labels.last.id),
        throwsStateError);
    expect((await db.getDailyStat(day))!.effectiveTime, 120000);
  });

  test('删除自定义标签会移除关联和自动标注，日统计重新计算', () async {
    await db.insertRecords([entry(0), entry(1)]);
    final rows = await db.getUsageStatsRecordsByDate(day);
    addTearDown(db.close);
    final id = await db.insertLabel(
        UserLabelsCompanion.insert(name: '报告', emoji: '', color: 0xFFBBBBBB));
    await db.setSegmentLabel(
        first: rows.first,
        recordIds: [rows.first.id],
        timelineStarts: [rows.first.startTime],
        labelId: id,
        pin: true);
    await db.deleteLabel(id);
    expect(await db.getPinnedLabelId('edu.example'), isNull);
    expect(await db.getLabelsByRecord(rows.first.id), isEmpty);
    expect((await db.getDailyStat(day))!.unlabeledTime, 120000);
    expect(await db.getUsageStatsRecordsByDate(day), hasLength(2));
  });

  testWidgets('报告页合并片段不计间隔，修改后整段与专注率同步更新', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final goal = await db.into(db.goals).insert(GoalsCompanion.insert(
          title: '论文',
          plannedDuration: 4,
          startTime: start,
          endTime: Value(start + 4 * 60000),
          status: 'completed',
          createdAt: day,
        ));
    await db.insertRecord(entry(0, goal: goal));
    await db.insertRecord(entry(1, goal: goal));
    final saved = await db.getGoalById(goal);
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
          theme: AppTheme.lightTheme, home: GoalReportPage(goal: saved!)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('2分0秒'), findsOneWidget);
    await tester.ensureVisible(find.text('学习助手'));
    await tester.tap(find.text('学习助手'));
    await tester.pumpAndSettle();
    expect(find.text('选择标签'), findsOneWidget);
    await tester.tap(find.text('学习'));
    await tester.pumpAndSettle();
    expect(find.byType(UsageLabelSheet), findsNothing);
    expect((await db.getGoalStats(goal))['effective'], 120000);
    expect(find.textContaining('50.0%'), findsWidgets);
    await closeTestDb(tester);
  });
}
