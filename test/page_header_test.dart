import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/widgets/page_header.dart';
import 'package:time_anchor/features/goals/widgets/permission_status_banner.dart';

void main() {
  testWidgets('窄屏下统一页头与三个操作按钮不会溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: AppPageHeader(
              title: '目标',
              subtitle: '设定目标，追踪专注',
              actions: [
                AppHeaderButton(
                  icon: Icons.analytics_outlined,
                  tooltip: '趋势',
                  onPressed: () {},
                ),
                AppHeaderButton(
                  icon: Icons.local_fire_department_outlined,
                  tooltip: '热力图',
                  onPressed: () {},
                ),
                AppHeaderButton(
                  icon: Icons.add_rounded,
                  tooltip: '新建',
                  filled: true,
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('目标'), findsOneWidget);
    expect(find.byTooltip('新建'), findsOneWidget);
  });

  testWidgets('权限提示只要求「使用情况访问」，无障碍不再作为缺失项', (tester) async {
    const usageChannel = MethodChannel('com.looksee.app/usage_stats');
    const accessibilityChannel = MethodChannel('com.looksee.app/accessibility');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      usageChannel,
      (call) async => false,
    );
    messenger.setMockMethodCallHandler(
      accessibilityChannel,
      (call) async => false,
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(usageChannel, null);
      messenger.setMockMethodCallHandler(accessibilityChannel, null);
    });

    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PermissionStatusBanner(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.text('开启「使用情况访问」后自动开始记录'), findsOneWidget);
    // 提示条里不再出现「无障碍服务」这个缺失项——它在不少系统上会被
    // 自动关闭，当成必修项只会让用户反复回来重开。
    expect(find.text('无障碍服务'), findsNothing);
    expect(find.text('去开启'), findsOneWidget);
  });

  testWidgets('只有使用情况访问也授权后，提示条才彻底消失', (tester) async {
    const usageChannel = MethodChannel('com.looksee.app/usage_stats');
    const accessibilityChannel = MethodChannel('com.looksee.app/accessibility');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(usageChannel, (call) async => true);
    messenger.setMockMethodCallHandler(
      accessibilityChannel,
      (call) async => false,
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(usageChannel, null);
      messenger.setMockMethodCallHandler(accessibilityChannel, null);
    });

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PermissionStatusBanner(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump(const Duration(milliseconds: 100));

    // 无障碍未开，但记录靠 UsageStats 就能完成，不该再挂着提示
    expect(find.text('开启「使用情况访问」后自动开始记录'), findsNothing);
  });
}
