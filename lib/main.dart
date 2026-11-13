import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/app_background.dart';
import 'core/widgets/app_bottom_nav.dart';
import 'core/database/app_database.dart';
import 'core/services/maintenance_service.dart';
import 'features/ai/ai_assistant_page.dart';
import 'features/onboarding/onboarding_page.dart';
import 'features/timeline/timeline_page.dart';
import 'features/stats/stats_page.dart';
import 'features/goals/goal_tracking_page.dart';
import 'features/settings/settings_page.dart';
import 'providers/theme_provider.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 初始化中文日期本地化数据
  await initializeDateFormatting('zh_CN', null);
  // 数据库采用懒连接，构造本身不做 IO
  final db = AppDatabase();

  runApp(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
      ],
      child: const TimeAnchorApp(),
    ),
  );

  // 数据维护改到首帧之后异步执行。
  // 之前这三件事（去重、清脏数据、重算统计）是 runApp() 之前同步 await 的，
  // 记录一多就会先白屏几秒才出界面。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    MaintenanceService.runIfDue(db);
  });
}

class TimeAnchorApp extends ConsumerWidget {
  const TimeAnchorApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    return MaterialApp(
      title: '时光锚',
      debugShowCheckedModeBanner: false,
      // 之前只调了 initializeDateFormatting（那只影响 intl 的格式化），
      // Material 自带组件仍是英文：日期选择器会显示 "October 2026" 和 OK/CANCEL，
      // 文本选择菜单也是 Copy/Paste。这里补上中文本地化。
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      locale: const Locale('zh', 'CN'),
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      // 深色底必须配浅色状态栏/导航栏图标，否则时间、电量会“消失”。
      builder: (context, child) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: dark
              ? SystemUiOverlayStyle.light.copyWith(
                  statusBarColor: Colors.transparent,
                  systemNavigationBarColor: AppTheme.darkBg,
                  systemNavigationBarIconBrightness: Brightness.light,
                )
              : SystemUiOverlayStyle.dark.copyWith(
                  statusBarColor: Colors.transparent,
                  systemNavigationBarColor: Colors.white,
                  systemNavigationBarIconBrightness: Brightness.dark,
                ),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const MainShell(),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  // 中央是「小智」，打开 App 仍然直接落在 AI 助手。
  int _currentIndex = 2;

  final List<Widget> _pages = const [
    GoalTrackingPage(),
    TimelinePage(),
    AiAssistantPage(),
    StatsPage(),
    SettingsPage(),
  ];

  @override
  void initState() {
    super.initState();
    // 首次启动弹引导；读完返回后落在「目标」页——
    // 引导刚讲完怎么建目标，默认的 AI 页会让人找不到入口。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (!await OnboardingPage.shouldShow()) return;
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const OnboardingPage(),
          fullscreenDialog: true,
        ),
      );
      if (mounted) setState(() => _currentIndex = 0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      backgroundColor: Colors.transparent,
      extendBody: true,
      body: AppBackground(
        child: Padding(
          // 给悬浮底部导航留出空间；中央「小智」圆钮还会向上浮出 16，
          // 这里一并预留，避免输入框/列表最后一行被圆钮盖住。
          padding: EdgeInsets.only(bottom: 108 + bottomSafe),
          child: IndexedStack(
            index: _currentIndex,
            children: _pages,
          ),
        ),
      ),
      bottomNavigationBar: AppBottomNav(
        currentIndex: _currentIndex,
        onTap: (index) => setState(() => _currentIndex = index),
      ),
    );
  }
}
