import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/core/theme/app_theme.dart';
import 'package:time_anchor/features/timeline/widgets/timeline_gantt.dart';

void main() {
  testWidgets('新版时间轴可在窄屏展示概览、刻度和真实分段', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final date = DateTime(2026, 10, 21);
    final start = date.add(const Duration(hours: 9));
    AppUsageRecord record(
      int id,
      int minute,
      int durationMinutes,
    ) {
      final recordStart = start.add(Duration(minutes: minute));
      return AppUsageRecord(
        id: id,
        packageName: 'com.example.study',
        appName: '学习应用',
        appCategory: 'productivity',
        date: date,
        startTime: recordStart.millisecondsSinceEpoch,
        endTime: recordStart
            .add(Duration(minutes: durationMinutes))
            .millisecondsSinceEpoch,
        duration: durationMinutes * 60 * 1000,
        launchCount: 1,
        goalId: null,
      );
    }

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 700,
              child: TimelineGantt(
                records: [
                  record(1, 0, 10),
                  record(2, 25, 15),
                ],
                date: date,
                loadRecordLabels: false,
                onRecordTap: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.text('使用概览'), findsOneWidget);
    expect(find.text('使用总时长'), findsOneWidget);
    // 25 分钟（10 + 15），必须来自记录本身，而不是外部传入的系统累计值。
    // 概览和左侧应用行都会显示同一个数字。
    expect(find.text('25分钟'), findsWidgets);
    expect(find.text('学习应用'), findsOneWidget);
    expect(find.text('09:00'), findsWidgets);
  });
}
