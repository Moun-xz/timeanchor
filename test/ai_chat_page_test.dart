import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/core/services/usage_stats_service.dart';
import 'package:time_anchor/core/services/usage_sync_coordinator.dart';
import 'package:time_anchor/core/theme/app_theme.dart';
import 'package:time_anchor/features/ai/ai_assistant_page.dart';

class _FakeUsageStatsService extends UsageStatsService {
  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<List<AppUsageTotal>> queryDailyAppTotals(DateTime date) async =>
      const [];

  @override
  Future<List<Map<String, dynamic>>> queryUsageSessions({
    required DateTime from,
    required DateTime to,
  }) async =>
      const [];
}

void main() {
  late AppDatabase db;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    // 两个用例各开一个内存库；测试进程结束统一回收，不在这里 close。
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues({});
    // 权限条会走平台通道；测试里没有真机，必须给一个立即返回的 mock，
    // 否则 invokeMethod 会一直等不到回调，整条 widget test 挂住。
    const accessibility = MethodChannel('com.looksee.app/accessibility');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibility, (call) async => false);
    const usage = MethodChannel('com.looksee.app/usage_stats');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(usage, (call) async => true);
  });

  // 不在这里 close：页面里的 _prepareContext 还在并发读库，
  // 立刻 close 会等这些查询结束，测试进程就挂住了。
  // 内存库随测试进程结束回收，不影响其他用例。

  testWidgets('今日洞察是聊天流的第一条消息，而不是独立卡片', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          usageStatsServiceProvider.overrideWithValue(_FakeUsageStatsService()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: AiAssistantPage()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    expect(tester.takeException(), isNull);
    expect(find.text('小智 · 今日洞察'), findsOneWidget);
    expect(find.text('生成今日洞察'), findsOneWidget);
    // 对话输入框和快捷提问都还在，洞察没有把聊天区挤掉。
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('帮我分析今天的手机使用情况'), findsOneWidget);
    // 输入框必须贴着页面底部，不能因为重复叠加底部安全区而跑到屏幕中间。
    final inputBottom = tester.getBottomLeft(find.byType(TextField)).dy;
    final screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(inputBottom, greaterThan(screenHeight - 40));
  });

  testWidgets('本地已有记录时，小智能读到真实时长而不是 0 分钟', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: 'com.example.study',
            appName: '学习应用',
            startTime:
                today.add(const Duration(hours: 9)).millisecondsSinceEpoch,
            endTime: today
                .add(const Duration(hours: 9, minutes: 40))
                .millisecondsSinceEpoch,
            duration: 40 * 60 * 1000,
            date: today,
          ),
        );

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          usageStatsServiceProvider.overrideWithValue(_FakeUsageStatsService()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: AiAssistantPage()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    await tester.tap(find.text('帮我分析今天的手机使用情况'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(tester.takeException(), isNull);
    expect(find.textContaining('总使用 40 分钟'), findsOneWidget);
    expect(find.textContaining('学习应用: 40 分钟'), findsOneWidget);
  });

  testWidgets('同步成功后小智会重新读取数据，不会一直停在 0 分钟', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          usageStatsServiceProvider.overrideWithValue(_FakeUsageStatsService()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: AiAssistantPage()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    // 模拟时间轴同步完成：先把真实记录写进库，再把同步状态置为 success。
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: 'com.example.study',
            appName: '学习应用',
            startTime:
                today.add(const Duration(hours: 9)).millisecondsSinceEpoch,
            endTime: today
                .add(const Duration(hours: 9, minutes: 40))
                .millisecondsSinceEpoch,
            duration: 40 * 60 * 1000,
            date: today,
          ),
        );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AiAssistantPage)),
    );
    container.read(usageSyncStateProvider.notifier).state =
        UsageSyncState(phase: UsageSyncPhase.success, lastSuccessAt: now);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.text('帮我分析今天的手机使用情况'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(tester.takeException(), isNull);
    expect(find.textContaining('总使用 40 分钟'), findsOneWidget);
  });

  testWidgets('今天的缓存洞察会作为助手消息展示在聊天流里', (tester) async {
    final now = DateTime.now();
    final key = 'ai_insight_${now.year}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    SharedPreferences.setMockInitialValues({
      key: '今天总共用了 51 分钟，主要集中在抖音。',
    });

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          usageStatsServiceProvider.overrideWithValue(_FakeUsageStatsService()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: AiAssistantPage()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    expect(tester.takeException(), isNull);
    expect(find.textContaining('今天总共用了 51 分钟'), findsOneWidget);
  });
}
