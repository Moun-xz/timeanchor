import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/accessibility_service.dart';
import '../../../core/services/usage_stats_service.dart';
import '../../../core/theme/app_theme.dart';

/// 权限状态常驻提示条。
///
/// 之前的问题是：只有冷启动会弹一次授权对话框，用户点「暂不开启」之后
/// 本次运行内就不再提示，而界面看起来一切正常——记录不到数据也不报错，
/// 用户只会觉得「这 App 记不住东西」。这里补一条会一直挂着、直到权限
/// 真正开启才消失的提示。
class PermissionStatusBanner extends ConsumerStatefulWidget {
  const PermissionStatusBanner({super.key});

  @override
  ConsumerState<PermissionStatusBanner> createState() =>
      _PermissionStatusBannerState();
}

class _PermissionStatusBannerState extends ConsumerState<PermissionStatusBanner>
    with WidgetsBindingObserver {
  bool _checked = false;
  bool _accessibilityOk = false;
  bool _usageOk = false;

  bool get _allOk => _accessibilityOk && _usageOk;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 等系统服务就绪，太早查 MIUI 会误报未授权
    Future.delayed(const Duration(milliseconds: 800), _check);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 用户从系统设置页回来时重新检测，权限一开提示条自动消失
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(milliseconds: 1000), _check);
    }
  }

  Future<void> _check() async {
    if (!mounted) return;
    final accessibilityOk = await AccessibilityService.isEnabled();
    if (!mounted) return;
    bool usageOk;
    try {
      usageOk = await ref.read(usageStatsServiceProvider).hasPermission();
    } catch (_) {
      usageOk = false;
    }
    if (!mounted) return;
    setState(() {
      _accessibilityOk = accessibilityOk;
      _usageOk = usageOk;
      _checked = true;
    });
  }

  Future<void> _openSettings() async {
    // 先补核心的那一项：无障碍服务负责目标窗口内的秒级记录
    if (!_accessibilityOk) {
      await AccessibilityService.openSettings();
      return;
    }
    await ref.read(usageStatsServiceProvider).requestPermission();
  }

  @override
  Widget build(BuildContext context) {
    if (!_checked || _allOk) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final missing = <String>[
      if (!_accessibilityOk) '无障碍服务（目标内秒级切换）',
      if (!_usageOk) '使用情况访问（全天汇总）',
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: AppTheme.warningColor.withValues(alpha: 0.08),
        border: Border.all(
          color: AppTheme.warningColor.withValues(alpha: 0.28),
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: AppTheme.warningColor,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '还有权限没开，现在记录不全',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.warningColor,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '缺少：${missing.join('、')}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 12,
                    height: 1.45,
                    color: AppTheme.warningColor.withValues(alpha: 0.85),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          TextButton(
            onPressed: _openSettings,
            style: TextButton.styleFrom(
              foregroundColor: AppTheme.warningColor,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '去开启',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
