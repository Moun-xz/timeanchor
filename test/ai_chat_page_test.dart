import 'package:intl/date_symbol_data_local.dart';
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
import 'package:time_anchor/main.dart';
import 'package:time_anchor/core/services/maintenance_service.dart';
import 'package:time_anchor/core/services/chat_history_store.dart';
import 'package:time_anchor/core/services/llm_service.dart';
import 'package:time_anchor/core/widgets/app_bottom_nav.dart';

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

  testWidgets('真实主页跟随键盘、保留草稿，支持发送、快捷时长和再次开始', (tester) async {
    SharedPreferences.setMockInitialValues({'onboarding_done_v1': true});
    await initializeDateFormatting('zh_CN');
    await MaintenanceService.runIfDue(db);
    final view = tester.view;
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(360, 720);
    view.viewPadding = const FakeViewPadding(bottom: 24);
    view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        usageStatsServiceProvider.overrideWithValue(_FakeUsageStatsService()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: const MainShell()),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final field = find.byType(TextField);
    final before = tester.getBottomLeft(field).dy;
    expect(find.byType(AppBottomNav), findsOneWidget);
    await tester.enterText(field, '帮我看看今天的用时');
    view.padding = FakeViewPadding.zero;
    for (final height in [120.0, 312.0, 465.0]) {
      view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      final gap = 720 - height - tester.getBottomLeft(field).dy;
      expect(gap, inInclusiveRange(0, 20));
      expect(find.byType(AppBottomNav), findsNothing);
    }
    view.viewInsets = FakeViewPadding.zero;
    view.padding = const FakeViewPadding(bottom: 24);
    await tester.pump();
    expect(tester.getBottomLeft(field).dy, before);
    expect(find.text('帮我看看今天的用时'), findsOneWidget);
    expect(find.byType(AppBottomNav), findsOneWidget);
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.textContaining('本地分析'), findsOneWidget);
    await tester.tap(find.text('目标').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('新建目标'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '课程论文');
    await tester.tap(find.text('25 分钟'));
    await tester.pump();
    expect(find.text('25'), findsOneWidget);
    await tester.tap(find.text('开始'));
    await tester.pumpAndSettle();
    expect((await db.getActiveGoal())?.plannedDuration, 25);
    await tester.tap(find.byTooltip('结束目标'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成了'));
    await tester.pumpAndSettle();
    expect(find.text('查看报告'), findsOneWidget);
    await tester.tap(find.byTooltip('再次开始'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '课程论文'), findsOneWidget);
    expect(find.widgetWithText(TextField, '25'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await db.getActiveGoal(), isNull);
    expect((await db.getAllGoals()).length, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets('恢复长对话后显示最新一条，往上看历史消息时可返回底部', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    await ChatHistoryStore.save([
      for (var i = 0; i < 24; i++)
        ChatTurn(role: i.isEven ? 'user' : 'assistant', content: '历史消息$i'),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        usageStatsServiceProvider.overrideWithValue(_FakeUsageStatsService()),
      ],
      child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(body: AiAssistantPage())),
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('历史消息23').hitTestable(), findsOneWidget);
    final list = find.byType(ListView).first;
    await tester.drag(list, const Offset(0, 420));
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到最新消息'), findsOneWidget);
    await tester.tap(find.byTooltip('回到最新消息'));
    await tester.pumpAndSettle();
    expect(find.text('历史消息23').hitTestable(), findsOneWidget);
    expect(find.byTooltip('回到最新消息'), findsNothing);
    await tester.tap(find.byTooltip('清空对话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(await ChatHistoryStore.load(), isEmpty);
    expect(find.text('生成今日洞察'), findsOneWidget);
  });
}
