import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:drift/drift.dart' show Value;
import 'package:path_provider/path_provider.dart';

import '../../core/constants/app_constants.dart';
import '../../core/database/app_database.dart';
import '../../core/services/usage_stats_service.dart';
import '../../core/services/accessibility_service.dart';
import '../../core/services/chat_history_store.dart';
import '../../core/services/demo_data_service.dart';
import '../../core/services/llm_service.dart';
import '../../core/services/usage_sync_coordinator.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/label_avatar.dart';
import '../../core/widgets/page_header.dart';
import '../../providers/theme_provider.dart';
import '../stats/stats_page.dart';
import '../timeline/timeline_page.dart';
import '../goals/goal_tracking_page.dart';
import 'data_export_page.dart';
import 'account_page.dart';
import '../../core/accounts/profile.dart';
import '../../core/accounts/history_backup.dart';
import '../../core/accounts/account_controller.dart';

// 全局标签流 Provider
final allLabelsProvider = StreamProvider<List<UserLabel>>((ref) {
  return ref.watch(databaseProvider).watchAllLabels();
});

// ✅ 权限状态 Provider（StateProvider，支持手动刷新）
final accessibilityPermissionProvider = StateProvider<bool>((ref) => false);

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage>
    with WidgetsBindingObserver {
  bool _accessibilityEnabled = false;
  bool _usageEnabled = false;
  bool _batteryOptimized = false;
  bool? _lastAllOk;
  Timer? _permissionTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // ✅ 冷启动/Tab 切换时延迟检测，避免系统未准备好时误报无权限
    _permissionTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) _refreshPermissionStatus();
    });
  }

  @override
  void dispose() {
    _permissionTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// App 从后台回来（例如：用户在系统无障碍设置页完成操作后回到 App）
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // ✅ 延迟 800ms：MIUI/HyperOS 开启无障碍权限后系统需要一点时间更新状态
      _permissionTimer?.cancel();
      _permissionTimer = Timer(const Duration(seconds: 1), () {
        if (mounted) _refreshPermissionStatus();
      });
    }
  }

  Future<void> _refreshPermissionStatus() async {
    final isEnabled = await AccessibilityService.isEnabled();
    final batteryOptimized =
        await AccessibilityService.isIgnoringBatteryOptimizations();
    bool usageEnabled = false;
    try {
      usageEnabled = await ref.read(usageStatsServiceProvider).hasPermission();
    } catch (_) {
      usageEnabled = false;
    }
    if (mounted) {
      setState(() {
        _accessibilityEnabled = isEnabled;
        _usageEnabled = usageEnabled;
        _batteryOptimized = batteryOptimized;
      });
      // 同步只看「使用情况访问」。原来这里是 isEnabled && usageEnabled，
      // 无障碍没开就永远不触发同步——权限明明齐了、数据却一直不刷新。
      if (usageEnabled && _lastAllOk == false) {
        requestUsageDataSyncAfterPermission(ref);
      }
      _lastAllOk = usageEnabled;
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    final labelsAsync = ref.watch(allLabelsProvider);
    final theme = Theme.of(context);
    final successInk = AppTheme.successInk(theme.brightness);
    final warningInk = AppTheme.warningInk(theme.brightness);

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          const AppPageHeader(
            title: '设置',
            subtitle: '权限、视觉与数据管理',
            actions: [SyncStatusPill(compact: true)],
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AccountTile(),
                  const SizedBox(height: 12),
                  _SectionTitle(title: '本机数据同步'),
                  Card(
                    child: ListTile(
                      leading: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: AppTheme.primaryColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.sync_rounded,
                          color: AppTheme.primaryColor,
                          size: 20,
                        ),
                      ),
                      title: const Text(
                        '立即同步使用记录',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: const Text(
                        '重建今天并补齐最近 7 天',
                        style: TextStyle(fontSize: 12),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => requestUsageDataSync(ref),
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SectionTitle(title: '外观'),
                  Card(
                    child: Column(
                      children: [
                        _ThemeOptionTile(
                          label: '浅色',
                          icon: Icons.light_mode_rounded,
                          selected: themeMode == ThemeMode.light,
                          onTap: () => ref
                              .read(themeModeProvider.notifier)
                              .setMode(ThemeMode.light),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        _ThemeOptionTile(
                          label: '深色',
                          icon: Icons.dark_mode_rounded,
                          selected: themeMode == ThemeMode.dark,
                          onTap: () => ref
                              .read(themeModeProvider.notifier)
                              .setMode(ThemeMode.dark),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        _ThemeOptionTile(
                          label: '跟随系统',
                          icon: Icons.brightness_auto_rounded,
                          selected: themeMode == ThemeMode.system,
                          onTap: () => ref
                              .read(themeModeProvider.notifier)
                              .setMode(ThemeMode.system),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SectionTitle(title: '权限管理'),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.orange.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.query_stats_rounded,
                                color: Colors.orange, size: 20),
                          ),
                          title: const Text(
                            '使用记录权限',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text('App 使用时间监控所必须',
                              style: TextStyle(fontSize: 12)),
                          trailing: TextButton.icon(
                            onPressed: () async {
                              await ref
                                  .read(usageStatsServiceProvider)
                                  .requestPermission();
                            },
                            icon: Icon(
                              _usageEnabled
                                  ? Icons.check_circle
                                  : Icons.warning_amber_rounded,
                              size: 16,
                              color: _usageEnabled ? successInk : warningInk,
                            ),
                            label: Text(_usageEnabled ? '已授权' : '去授权'),
                            style: TextButton.styleFrom(
                              foregroundColor:
                                  _usageEnabled ? successInk : warningInk,
                            ),
                          ),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        // 无障碍是**可选增强**：开着时目标记录实时落库，
                        // 关着时前台服务改用 UsageStats 事件流写同一批会话。
                        // 之前这里把它写成「所必须」并用红色警告催开，但它在
                        // MIUI/HyperOS 上会被系统反复清掉，用户只能无限重开；
                        // 对数据本身并无影响，所以改成中性语气。
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.blue.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.accessibility_new_rounded,
                                color: Colors.blue, size: 20),
                          ),
                          title: const Row(
                            children: [
                              Text(
                                '无障碍服务',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              SizedBox(width: 6),
                              Text(
                                '可选',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                          subtitle: Text(
                            _accessibilityEnabled
                                ? '已开启：目标记录实时落库'
                                : '未开启：自动改用系统事件流记录，统计结果一致',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: TextButton.icon(
                            onPressed: () async {
                              await _openAccessibilitySettings(context);
                              // 返回后延迟刷新（给系统时间更新权限状态）
                              await Future.delayed(
                                  const Duration(milliseconds: 800));
                              await _refreshPermissionStatus();
                            },
                            icon: Icon(
                              _accessibilityEnabled
                                  ? Icons.check_circle
                                  : Icons.tune_rounded,
                              size: 16,
                              color: _accessibilityEnabled
                                  ? successInk
                                  : theme.colorScheme.onSurface
                                      .withValues(alpha: 0.5),
                            ),
                            label: Text(_accessibilityEnabled ? '已开启' : '开启'),
                            style: TextButton.styleFrom(
                              foregroundColor: _accessibilityEnabled
                                  ? successInk
                                  : theme.colorScheme.onSurface
                                      .withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.teal.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.battery_saver_rounded,
                                color: Colors.teal, size: 20),
                          ),
                          title: const Text(
                            '后台运行保护',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text(
                            '允许忽略电池优化，降低服务被系统清理的概率',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: TextButton.icon(
                            onPressed: _batteryOptimized
                                ? null
                                : () async {
                                    await AccessibilityService
                                        .requestIgnoreBatteryOptimizations();
                                    await Future.delayed(
                                        const Duration(milliseconds: 900));
                                    await _refreshPermissionStatus();
                                  },
                            icon: Icon(
                              _batteryOptimized
                                  ? Icons.check_circle
                                  : Icons.settings_rounded,
                              size: 16,
                            ),
                            label: Text(
                              _batteryOptimized ? '已开启' : '去设置',
                            ),
                            style: TextButton.styleFrom(
                              foregroundColor: _batteryOptimized
                                  ? successInk
                                  : theme.colorScheme.primary,
                              disabledForegroundColor: successInk,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SectionTitle(title: '数据导出'),
                  Card(
                    child: ListTile(
                      leading: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.download_rounded,
                            color: Colors.green, size: 20),
                      ),
                      title: const Text(
                        '导出数据',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: const Text(
                        '导出为 CSV 或 JSON 格式',
                        style: TextStyle(fontSize: 12),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const DataExportPage(),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SectionTitle(title: '标签管理'),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.purple.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.label_rounded,
                                color: Colors.purple, size: 20),
                          ),
                          title: const Text(
                            '我的标签',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '共 ${labelsAsync.value?.length ?? 0} 个标签',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () =>
                              _showLabelManager(context, ref, labelsAsync),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.teal.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.auto_awesome_rounded,
                                color: Colors.teal, size: 20),
                          ),
                          title: const Text(
                            '标签统计',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text('查看各标签的使用情况',
                              style: TextStyle(fontSize: 12)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _showLabelStats(context, ref),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SectionTitle(title: '数据管理'),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.amber.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.refresh_rounded,
                                color: Colors.amber, size: 20),
                          ),
                          title: const Text(
                            '重新计算统计数据',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text('手动触发统计更新',
                              style: TextStyle(fontSize: 12)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _showRefreshStatsDialog(context, ref),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.teal.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.science_outlined,
                                color: Colors.teal, size: 20),
                          ),
                          title: const Text(
                            '生成演示数据',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: const Text('一键生成 7 天示例目标与专注记录（演示/评审用）',
                              style: TextStyle(fontSize: 12)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _showDemoDataDialog(context, ref),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: Colors.red.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.delete_sweep_rounded,
                                color: Colors.red, size: 20),
                          ),
                          title: const Text(
                            '清除当前本机数据',
                            style: TextStyle(
                                fontWeight: FontWeight.w600, color: Colors.red),
                          ),
                          subtitle: const Text('删除所有记录(预设标签保留)',
                              style: TextStyle(fontSize: 12)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _showClearDataDialog(context, ref),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SectionTitle(title: '数据存储'),
                  const Card(child: _StoragePathTile()),

                  const SizedBox(height: 20),
                  _SectionTitle(title: 'AI 复盘服务'),
                  // 之前只能在目标复盘页的临时弹窗里填 Key，填完看不到、也删不掉，
                  // 而隐私政策又承诺「不接受可不用」，所以必须给一个正经入口。
                  const _AiServiceCard(),
                  const SizedBox(height: 20),
                  _SectionTitle(title: '关于'),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color:
                                  AppTheme.primaryColor.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Text('👁',
                                style: TextStyle(fontSize: 18),
                                textAlign: TextAlign.center),
                          ),
                          title: const Text(
                            '时光锚 TimeAnchor',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(AppInfo.displayVersion),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          title: const Text('隐私政策'),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () => _showPrivacyPolicy(context),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          title: const Text('使用条款'),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () => _showTermsOfService(context),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 跳转到系统无障碍设置页，并在返回后显示提示
  Future<void> _openAccessibilitySettings(BuildContext context) async {
    await AccessibilityService.openSettings();
    // 延迟一点等用户返回，然后给个提示
    await Future.delayed(const Duration(milliseconds: 800));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请在无障碍服务列表中找到"时光锚"并开启'),
          duration: Duration(seconds: 4),
        ),
      );
    }
  }

  void _showLabelManager(BuildContext context, WidgetRef ref,
      AsyncValue<List<UserLabel>> labelsAsync) {
    labelsAsync.whenData((labels) async {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _LabelManagerPage(labels: labels),
        ),
      );
      ref.invalidate(allLabelsProvider);
    });
  }

  void _showLabelStats(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (_) => _LabelStatsDialog(ref: ref),
    );
  }

  /// 演示数据注入：现场演示/答辩时不必提前几天养真实数据，
  /// 一键生成 7 天目标与专注记录，AI 复盘可以现场点「生成」演示真实链路。
  Future<void> _showDemoDataDialog(BuildContext context, WidgetRef ref) async {
    final already = await DemoDataService.isInjected();
    if (!context.mounted) return;
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('生成演示数据'),
        content: Text(already
            ? '演示数据已经生成过一次，重复注入会让趋势数字翻倍。\n\n如果要看新的效果，请先用「清除当前本机数据」再回来生成。'
            : '将生成最近 7 天的示例目标（含专注记录与标签），'
                '覆盖目标列表、报告、专注度分析、趋势统计和目标历史。\n\n'
                '· 全天时间轴不受影响（那部分依赖真实权限数据）\n'
                '· AI 复盘保持空白，方便现场演示真实生成链路\n'
                '· 不想要了可用「清除当前本机数据」一键清掉'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          if (!already)
            FilledButton(
              onPressed: () async {
                Navigator.pop(dialogContext);
                final db = ref.read(databaseProvider);
                final count = await DemoDataService.inject(db);
                // 目标相关 provider 全部失效，各页回到列表即可看到新数据
                ref.invalidate(allGoalsProvider);
                ref.invalidate(todayGoalStatsProvider);
                ref.invalidate(completionRateTrendProvider);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('✅ 已生成 $count 天演示数据，去「目标」页看看吧'),
                    ),
                  );
                }
              },
              child: const Text('生成'),
            ),
        ],
      ),
    );
  }

  void _showRefreshStatsDialog(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重新计算统计数据'),
        content: const Text('这将重新计算所有日期的统计数据,可能需要一些时间。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () async {
              final db = ref.read(databaseProvider);
              await db.refreshAllDailyStats();

              // 刷新 Provider 数据,确保 UI 更新
              ref.invalidate(allLabelsProvider);

              if (context.mounted) {
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('✅ 统计数据已重新计算')),
                );
              }
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _showClearDataDialog(BuildContext context, WidgetRef ref) async {
    if (ref.read(clearingDataProvider)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('清除当前本机数据'),
        content: const Text(
            '将删除本机使用记录、目标、模板、自定义标签、自动标注规则、统计数据、已保存的 AI 密钥、聊天记录与洞察缓存。预设标签会保留。\n\n其他账号和云端备份不受影响，自动备份将关闭。此操作无法撤销。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (!context.mounted || confirmed != true) return;
    final db = ref.read(databaseProvider);
    if (accounts.busy) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请等待备份操作结束')));
      return;
    }
    final clearing = ref.read(clearingDataProvider.notifier);
    clearing.state = true;
    try {
      await WidgetsBinding.instance.endOfFrame;
      await AccessibilityService.setActiveGoal(null);
      if (accounts.session != null) await accounts.enableAutomatic(false);
      await db.clearAllData();
      await db.forgetUndo();
      await LlmService.clearApiKey();
      await ChatHistoryStore.clear();
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs
          .getKeys()
          .where((k) => k.startsWith(Profile.key('ai_insight_')))
          .toList()) {
        await prefs.remove(key);
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('本机数据已清除，预设标签已保留')),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('部分数据未能清除，请重试')),
        );
      }
    } finally {
      if (mounted) {
        ref.invalidate(allLabelsProvider);
        ref.invalidate(allGoalsProvider);
        ref.invalidate(selectedFilterLabelProvider);
        ref.invalidate(dailyRecordsProvider);
        ref.invalidate(dailyAppUsageProvider);
        ref.invalidate(todayGoalStatsProvider);
        ref.invalidate(goalTopAppsProvider);
        ref.invalidate(completionRateTrendProvider);
        clearing.state = false;
      }
    }
  }

  void _showPrivacyPolicy(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('隐私政策'),
        content: const SingleChildScrollView(
          child: Text(
            '时光锚（TimeAnchor）隐私政策\n\n'
            '一、处理哪些数据\n'
            '本应用读取两类数据，均来自您主动授权的系统能力：\n'
            '1. 应用使用记录：各应用在前台的使用时长；授予无障碍服务后，目标期间的应用切换时刻。\n'
            '2. 您创建的目标：目标名称、计划时长、起止时间与备注。\n'
            '本应用不读取屏幕内容，不采集文字输入，不获取通讯录、位置或相册。\n\n'
            '二、数据存放在哪里\n'
            '使用记录默认保存在本机，登录可选。注册及登录会向 mounlab.cn 发送用户名和登录验证信息。\n'
            '主动备份或开启每日自动备份后，应用会将当前账号的目标、备注、复盘、应用名与包名、使用时间、标签、模板和统计在本机加密，通过 HTTPS 发送至腾讯云。云端仅保留最近一份备份，不含 AI 密钥及聊天记录。请妥善保管密码，忘记后无法解密。'
            '退出不会删除记录。可在账号页注销并删除云端备份，其他设备上的本地副本需分别清除。\n\n'
            '三、AI 功能的数据传输\n'
            '当您主动使用「AI 复盘」「今日洞察」或「AI 助手」时，本应用会把对应的时间汇总和应用名称发送给大语言模型服务方以生成分析文本。'
            '目标复盘包含目标名称、总时长、有效时长、息屏时长及耗时较长的应用名称；日常分析和对话包含每日使用时长、目标完成情况及应用名称。\n'
            '「AI 助手」是对话形式，除上述数据外还会发送您输入的对话内容及最近若干轮上下文。\n'
            '以上场景均不包含应用包名、屏幕内容或其他可识别个人身份的信息（解析不到应用名称时以「未知应用」代替，不会退化成包名）。'
            '若您不接受此项传输，请不要配置或使用 AI 功能，其余功能不受影响。\n\n'
            '四、权限说明\n'
            '1. 使用情况访问权限：读取应用使用时长统计，用于时间轴与统计页。\n'
            '2. 无障碍服务：仅监听应用窗口切换事件，用于目标期间的分心记录，不读取屏幕内容。\n'
            '两项权限均可在系统设置中随时关闭，关闭后相关功能停止记录，已存数据不受影响。\n\n'
            '五、共享与删除\n'
            '除上述账号、备份及 AI 功能的数据传输外，我们不会将您的数据提供给广告商，也不用于广告投放。\n'
            '您可以在「设置 → 清除当前本机数据」中随时删除当前模式的本机记录。\n\n'
            '六、联系我们\n'
            '如对本政策有疑问，可通过项目仓库提交 issue 与我们联系。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showTermsOfService(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('使用条款'),
        content: const SingleChildScrollView(
          child: Text(
            '时光锚(TimeAnchor) 使用条款\n\n'
            '1. 使用许可\n'
            '本应用仅供个人使用,不得用于商业目的。\n\n'
            '2. 免责声明\n'
            '本应用按"现状"提供,不提供任何明示或暗示的保证。\n\n'
            '3. 用户责任\n'
            '用户应合法合规地使用本应用,不得用于任何违法目的。\n\n'
            '4. 数据备份\n'
            '建议用户定期备份重要数据,我们不对数据丢失负责。\n\n'
            '5. 条款更新\n'
            '我们保留随时更新本条款的权利。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  const _SectionTitle({required this.title});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        title,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
        ),
      ),
    );
  }
}

class _ThemeOptionTile extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ThemeOptionTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primary.withValues(alpha: 0.12)
              : theme.colorScheme.onSurface.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon,
            color: selected
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurface.withValues(alpha: 0.4),
            size: 20),
      ),
      title: Text(label),
      trailing: selected
          ? Icon(Icons.check_circle, color: theme.colorScheme.primary, size: 20)
          : null,
      onTap: onTap,
    );
  }
}

class _LabelManagerPage extends ConsumerStatefulWidget {
  final List<UserLabel> labels;
  const _LabelManagerPage({required this.labels});

  @override
  ConsumerState<_LabelManagerPage> createState() => _LabelManagerPageState();
}

class _LabelManagerPageState extends ConsumerState<_LabelManagerPage> {
  Future<void> _showAddLabelDialog() async {
    final existingNames =
        ref.read(allLabelsProvider).valueOrNull?.map((l) => l.name).toSet() ??
            <String>{};

    final input = await showDialog<_NewLabelInput>(
      context: context,
      builder: (_) => _NewLabelDialog(existingNames: existingNames),
    );
    if (input == null) return;

    // 落库放在弹窗外部统一处理：弹窗只负责收集输入，
    // 失败时弹窗已经关闭，用 SnackBar 明确告诉用户，而不是静默什么都没有。
    try {
      final db = ref.read(databaseProvider);
      await db.addLabel(
        UserLabelsCompanion(
          name: Value(input.name),
          // emoji 是 NOT NULL 且没有默认值的列。之前没传它，
          // drift 在插入时直接抛异常，表现就是点「创建」毫无反应。
          emoji: Value(input.emoji),
          color: Value(input.color),
        ),
      );
      ref.invalidate(allLabelsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已创建标签「${input.name}」')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('创建失败：$e')),
        );
      }
    }
  }

  Future<void> _deleteLabel(UserLabel label) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('删除标签'),
        content: Text('确定要删除标签"${label.name}"吗?\n\n历史记录会保留，相关标注和自动标注规则将被移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('删除'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      final db = ref.read(databaseProvider);
      await db.deleteLabel(label.id);
      if (!mounted) return;
      ref.invalidate(dailyRecordsProvider);
      ref.invalidate(allLabelsProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = ref.watch(allLabelsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('标签管理'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            onPressed: _showAddLabelDialog,
          ),
        ],
      ),
      body: labels.when(
        data: (data) => ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: data.length,
          itemBuilder: (context, index) {
            final label = data[index];
            return Card(
              child: ListTile(
                leading: LabelAvatar(
                  color: Color(label.color),
                  emoji: label.emoji,
                  size: 40,
                ),
                title: Text(label.name),
                trailing: IconButton(
                  icon: const Icon(Icons.delete, color: Colors.red),
                  onPressed: () => _deleteLabel(label),
                ),
              ),
            );
          },
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败: $e')),
      ),
    );
  }
}

class _ColorOption extends StatelessWidget {
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _ColorOption({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // 浅色（黄、橙）上的白勾几乎看不见，按亮度反色
    final checkColor =
        color.computeLuminance() > 0.6 ? Colors.black87 : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? AppTheme.primaryColor : Colors.transparent,
            width: 2.5,
          ),
        ),
        child: selected ? Icon(Icons.check, color: checkColor, size: 20) : null,
      ),
    );
  }
}

/// 新建标签弹窗收集到的输入
class _NewLabelInput {
  const _NewLabelInput({
    required this.name,
    required this.emoji,
    required this.color,
  });

  final String name;
  final String emoji;
  final int color;
}

/// 新建标签弹窗。
///
/// 做成独立的有状态组件，而不是在页面 State 里 setState：
/// 弹窗是独立路由，页面的 setState 不会重建弹窗内容，
/// 之前点颜色时选中框永远停在初始的蓝色上。
class _NewLabelDialog extends StatefulWidget {
  const _NewLabelDialog({required this.existingNames});

  final Set<String> existingNames;

  @override
  State<_NewLabelDialog> createState() => _NewLabelDialogState();
}

class _NewLabelDialogState extends State<_NewLabelDialog> {
  static const _emojiChoices = [
    '📚',
    '💻',
    '🎓',
    '🏃',
    '😴',
    '🎮',
    '💬',
    '🛒',
    '📺',
    '✨',
    '🎵',
    '📝',
    '🍚',
    '🚶',
    '🧘',
    '🎨',
  ];

  static const _colorChoices = [
    Colors.red,
    Colors.orange,
    Colors.amber,
    Colors.green,
    Colors.teal,
    Colors.blue,
    Colors.indigo,
    Colors.purple,
    Colors.pink,
    Colors.blueGrey,
  ];

  final _nameController = TextEditingController();
  String _emoji = _emojiChoices.first;
  Color _color = Colors.blue;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入标签名称');
      return;
    }
    if (name.length > 12) {
      setState(() => _error = '名称最多 12 个字');
      return;
    }
    if (widget.existingNames.contains(name)) {
      setState(() => _error = '已经有同名标签了');
      return;
    }
    Navigator.pop(
      context,
      _NewLabelInput(
        name: name,
        emoji: _emoji,
        color: _color.toARGB32(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('新建标签'),
      scrollable: true,
      content: SizedBox(
        width: 320,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              autofocus: true,
              maxLength: 12,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: '标签名称',
                hintText: '例如：背单词',
                errorText: _error,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            _sectionLabel(theme, '选择图标'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _emojiChoices.map((e) {
                final selected = e == _emoji;
                return GestureDetector(
                  onTap: () => setState(() => _emoji = e),
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected
                          ? theme.colorScheme.primary.withValues(alpha: 0.22)
                          : theme.colorScheme.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: selected
                            ? AppTheme.primaryColor
                            : theme.colorScheme.outlineVariant,
                        width: selected ? 2 : 1,
                      ),
                    ),
                    child: Text(e, style: const TextStyle(fontSize: 18)),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            _sectionLabel(theme, '选择颜色'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _colorChoices
                  .map((c) => _ColorOption(
                        color: c,
                        selected: _color == c,
                        onTap: () => setState(() => _color = c),
                      ))
                  .toList(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('创建'),
        ),
      ],
    );
  }

  Widget _sectionLabel(ThemeData theme, String text) {
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _LabelStatsDialog extends ConsumerWidget {
  const _LabelStatsDialog({required this.ref});

  final WidgetRef ref;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final db = ref.watch(databaseProvider);
    final theme = Theme.of(context);

    return AlertDialog(
      title: const Text('标签统计'),
      contentPadding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      content: SizedBox(
        width: 300,
        child: FutureBuilder<Map<String, int>>(
          future: db.getLabelStats(),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              );
            }

            if (snapshot.hasError) {
              return Text('加载失败: ${snapshot.error}');
            }

            final stats = snapshot.data ?? {};
            final labels = ref.watch(allLabelsProvider);

            return labels.when(
              data: (data) {
                if (data.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('暂无标签'),
                  );
                }

                // 固定最大高度并允许滚动。原来是不可滚动的 Column，
                // 标签一多就直接顶破弹窗，最后一行的次数被「关闭」按钮盖住。
                return ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.5,
                  ),
                  child: Scrollbar(
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: data.length,
                      itemBuilder: (context, index) {
                        final label = data[index];
                        final count = stats[label.id.toString()] ?? 0;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              LabelAvatar(
                                color: Color(label.color),
                                emoji: label.emoji,
                                size: 36,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  label.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '$count 次',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: count == 0
                                      ? theme.colorScheme.onSurface
                                          .withValues(alpha: 0.45)
                                      : theme.colorScheme.onSurface
                                          .withValues(alpha: 0.65),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                );
              },
              loading: () => const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => Text('加载失败: $e'),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// AI 复盘服务配置卡片。
///
/// 原来 Key 只能在目标复盘页失败时弹出的临时弹窗里填，填完在设置里看不到、
/// 也删不掉——用户无法确认自己到底配没配，隐私政策里「不接受可以不用」
/// 也就没有对应的开关。
class _AiServiceCard extends ConsumerStatefulWidget {
  const _AiServiceCard();

  @override
  ConsumerState<_AiServiceCard> createState() => _AiServiceCardState();
}

class _AiServiceCardState extends ConsumerState<_AiServiceCard> {
  bool _loading = true;
  bool _ready = false;
  bool _testing = false;
  bool _hasUserKey = false;
  String _proxyUrl = '';
  String _provider = 'bailian';
  bool _builtinKey = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ready = await LlmService.isReady();
    final key = await LlmService.getApiKey();
    final proxy = await LlmService.getProxyUrl();
    final provider = await LlmService.getProvider();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _ready = ready;
      _hasUserKey = key != null && key.trim().isNotEmpty;
      _proxyUrl = proxy;
      _provider = provider;
      // 内置密钥：没有填 Key、也没配代理，但 isReady 为真
      _builtinKey = !_hasUserKey && proxy.isEmpty && ready;
    });
  }

  String get _statusText {
    final name = LlmService.providerLabel(_provider);
    if (_hasUserKey) return '$name · 使用你填写的 Key';
    if (_proxyUrl.isNotEmpty) return '使用内置代理服务';
    if (_builtinKey) return '$name · 使用内置演示密钥';
    return '未配置，将使用本地数据摘要';
  }

  /// 配置 AI 服务：选服务商 + 填 Key。
  ///
  /// 支持阿里云百炼和 DeepSeek——两家都是 OpenAI 兼容接口，
  /// 换的只是 base url 和模型名，解析逻辑完全共用。
  Future<void> _editKey() async {
    final controller = TextEditingController();
    var provider = _provider;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('AI 服务'),
          // 键盘弹起时内容区可滚动，避免“清除/取消/保存”被顶到上面与正文重叠。
          scrollable: true,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '先选服务商，再填对应平台的 API Key（DeepSeek Key 请选 DeepSeek，'
                '百炼 Key 请选阿里云百炼，选错会返回 401）。'
                'Key 只保存在本机，不会上传到我们的服务器。',
                style: TextStyle(fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                children: LlmService.providerIds.map((id) {
                  return ChoiceChip(
                    label: Text(LlmService.providerLabel(id)),
                    selected: provider == id,
                    onSelected: (_) => setLocal(() => provider = id),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: controller,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  hintText: provider == 'deepseek' ? 'sk-...' : 'sk-...',
                  border: const OutlineInputBorder(),
                  helperText: provider == 'deepseek'
                      ? '在 platform.deepseek.com 创建'
                      : '在阿里云百炼控制台创建',
                ),
              ),
              if (_hasUserKey) ...[
                const SizedBox(height: 8),
                Text(
                  '当前已保存一个 Key，保存新值会覆盖它。',
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(ctx)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.55),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            if (_hasUserKey)
              TextButton(
                onPressed: () async {
                  await LlmService.clearApiKey();
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _load();
                },
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('清除'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () async {
                final key = controller.text.trim();
                if (key.isEmpty) {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    const SnackBar(content: Text('请先填入 API Key')),
                  );
                  return;
                }
                await LlmService.saveProvider(provider);
                await LlmService.saveApiKey(key);
                if (ctx.mounted) Navigator.pop(ctx);
                await _load();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content:
                          Text('已保存 · ${LlmService.providerLabel(provider)}'),
                    ),
                  );
                }
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
  }

  Future<void> _testConnection() async {
    if (!_ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先配置 AI 服务')),
      );
      return;
    }
    setState(() => _testing = true);
    try {
      await LlmService.testConnection();
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('AI 服务连接成功'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is LlmException ? e.message : '连接测试失败：$e',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = _ready
        ? AppTheme.successInk(theme.brightness)
        : AppTheme.warningInk(theme.brightness);

    return Card(
      child: ListTile(
        leading: Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(Icons.auto_awesome, size: 20, color: color),
        ),
        title: const Text(
          'AI 复盘服务',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          _loading ? '检测中…' : _statusText,
          style: theme.textTheme.bodySmall?.copyWith(
            color: _ready
                ? theme.colorScheme.onSurface.withValues(alpha: 0.65)
                : AppTheme.warningInk(theme.brightness),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(
              onPressed: _loading || _testing ? null : _testConnection,
              child: _testing
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('测试'),
            ),
            IconButton(
              icon: const Icon(Icons.tune, size: 20),
              tooltip: '配置',
              onPressed: _loading ? null : _editKey,
            ),
          ],
        ),
        onTap: _loading ? null : _editKey,
      ),
    );
  }
}

/// 存储位置说明（只读）。
///
/// 之前这一行依赖 `storagePathStateProvider`，一旦底层抛错就显示
/// 「存储位置读取失败 + 重试」——但这条信息本来只是告诉用户「数据存在哪」，
/// 读不到具体路径不影响任何功能（数据库用的是 drift 的固定位置）。
/// 所以这里改成自己兜底：拿不到完整路径就显示「应用私有目录」，
/// 而不是把一个技术异常甩到设置页上。
class _StoragePathTile extends StatefulWidget {
  const _StoragePathTile();

  @override
  State<_StoragePathTile> createState() => _StoragePathTileState();
}

class _StoragePathTileState extends State<_StoragePathTile> {
  String? _path;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    String? path;
    try {
      final dir = await getApplicationDocumentsDirectory();
      path = dir.path;
    } catch (_) {
      // 读不到就用兜底文案，不影响功能，也不用打扰用户
      path = null;
    }
    if (!mounted) return;
    setState(() {
      _path = path;
      _loading = false;
    });
  }

  void _showInfo() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('数据存储说明'),
        content: Text(
          _path == null
              ? '所有记录都保存在应用私有目录中，其他应用无法读取。\n\n'
                  '该目录随应用卸载一并删除，无法被外部直接访问。'
              : '所有记录都保存在：\n$_path\n\n'
                  '这是应用私有目录，随应用卸载一并删除。\n'
                  '如需换机恢复，请在「账号与云备份」中主动备份。',
          style: const TextStyle(height: 1.6, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppTheme.primaryColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Icon(
          Icons.folder_open_rounded,
          color: AppTheme.primaryColor,
          size: 20,
        ),
      ),
      title: const Text(
        '存储位置',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        _loading ? '读取中…' : (_path ?? '应用私有目录'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(fontSize: 11),
      ),
      trailing: IconButton(
        icon: const Icon(Icons.info_outline, size: 18),
        onPressed: _loading ? null : _showInfo,
      ),
    );
  }
}
