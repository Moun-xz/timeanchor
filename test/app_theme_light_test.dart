import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/theme/app_theme.dart';
import 'package:time_anchor/core/widgets/app_background.dart';
import 'package:time_anchor/core/widgets/app_bottom_nav.dart';

void main() {
  testWidgets('浅色模式铺浅色背景，不再透出黑色 FlutterView', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(
          body: AppBackground(child: SizedBox.expand()),
        ),
      ),
    );

    final backgrounds = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .where((box) => box.decoration is BoxDecoration)
        .map((box) => box.decoration as BoxDecoration)
        .where((decoration) => decoration.gradient is LinearGradient)
        .toList();

    expect(backgrounds, isNotEmpty);
    final gradient = backgrounds.first.gradient! as LinearGradient;
    // 浅色背景的三个停靠点都必须是高亮度，不能是深蓝/黑色。
    for (final color in gradient.colors) {
      expect(color.computeLuminance(), greaterThan(0.85));
    }
  });

  testWidgets('浅色模式底部导航的普通文字是深色', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          bottomNavigationBar: AppBottomNav(
            currentIndex: 0,
            onTap: (_) {},
          ),
        ),
      ),
    );

    final label = tester.widget<Text>(find.text('时间轴'));
    expect(label.style?.color, isNotNull);
    // 深色文字的亮度低；白字/浅灰字会在浅色面板上“消失”。
    expect(label.style!.color!.computeLuminance(), lessThan(0.45));
  });
}
