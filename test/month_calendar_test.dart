import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/features/timeline/widgets/month_calendar_sheet.dart';

void main() {
  /// 把弹窗挂在按钮上，方便用 tester.tap 触发并拿到返回值
  Widget wrap(Widget child) => ProviderScope(child: MaterialApp(home: child));

  testWidgets('月历可以翻月、选中日期并返回', (tester) async {
    DateTime? picked;

    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await MonthCalendarSheet.show(
                    context,
                    selectedDate: DateTime(2026, 11, 2),
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2026, 11, 30),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 打开时定位到传入的月份
    expect(find.text('11 月'), findsOneWidget);
    expect(find.text('2026 年'), findsOneWidget);

    await tester.tap(find.text('15'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(picked, DateTime(2026, 11, 15));
  });

  testWidgets('上一个月份按钮在到达下界后不可再翻', (tester) async {
    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => MonthCalendarSheet.show(
                  context,
                  // 下界就在当月：往前翻应该被拦住
                  selectedDate: DateTime(2026, 11, 2),
                  firstDate: DateTime(2026, 11, 1),
                  lastDate: DateTime(2026, 11, 30),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.chevron_left_rounded));
    await tester.pumpAndSettle();

    // 没有翻到 10 月
    expect(find.text('11 月'), findsOneWidget);
    expect(find.text('10 月'), findsNothing);
  });

  testWidgets('窄屏下月历不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => MonthCalendarSheet.show(
                  context,
                  selectedDate: DateTime(2026, 11, 2),
                  firstDate: DateTime(2020),
                  lastDate: DateTime(2026, 11, 30),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('确定'), findsOneWidget);
    expect(find.text('回到今天'), findsOneWidget);
  });

  testWidgets('未来的日期置灰不可选', (tester) async {
    DateTime? picked;

    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await MonthCalendarSheet.show(
                    context,
                    selectedDate: DateTime(2026, 11, 2),
                    firstDate: DateTime(2020),
                    // 只到 10 号，11 号之后不可选
                    lastDate: DateTime(2026, 11, 10),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    // 点了 20 号也不会被采纳，返回的仍是初始选中日
    expect(picked, DateTime(2026, 11, 2));
  });
}
