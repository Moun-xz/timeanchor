import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/usage_stats_service.dart';
import '../../../core/services/usage_sync_coordinator.dart';
import '../../../core/theme/app_theme.dart';

/// 权限状态常驻提示条。
///
/// 这里**只**管「使用情况访问」（PACKAGE_USAGE_STATS）这一项权限。
///
/// 早期版本把「无障碍服务」也当成必需项：没开就一直挂一条橙色警告，
/// 而且提示条会跟着系统把授权撤掉而反复出现。实测下来这条路是错的：
/// - 无障碍在 MIUI / HyperOS 上会被系统、（部分机型的）清理工具、
///   甚至「省电策略」自动关闭，用户没法长期维持，只能反复回来重开；
/// - 而目标记录并不依赖它——前台服务会用 UsageStats 事件流把同一批
///   会话补写进目标轨（见 UsageCollectorService），精度一样，只是入库
///   晚几秒。
///
/// 所以现在：无障碍降级为**可选增强**，缺了不报警、不拦截、不催用户；
/// 缺少「使用情况访问」才提示——那才是真正没数据的情况。
class PermissionStatusBanner extends ConsumerStatefulWidget {
  const PermissionStatusBanner({super.key});

  @override
  ConsumerState<PermissionStatusBanner> createState() =>
      _PermissionStatusBannerState();
}

class _PermissionStatusBannerState extends ConsumerState<PermissionStatusBanner>
    with WidgetsBindingObserver {
  bool _checked = false;
  bool _usageOk = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 等系统服务就绪，太早查 MIUI 会误报未授权
    _timer = Timer(const Duration(milliseconds: 800), _check);
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 用户从系统设置页回来时重新检测，权限一开提示条自动消失
    if (state == AppLifecycleState.resumed) {
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 1), _check);
    }
  }

  Future<void> _check() async {
    if (!mounted) return;
    bool usageOk;
    try {
      usageOk = await ref.read(usageStatsServiceProvider).hasPermission();
    } catch (_) {
      usageOk = false;
    }
    if (!mounted) return;

    final newlyGranted = _checked && !_usageOk && usageOk;
    setState(() {
      _usageOk = usageOk;
      _checked = true;
    });

    if (newlyGranted) {
      // 只在「从缺权限变成权限齐全」时触发一次同步。
      // 之前每次 resume 都发一次，权限页/设置页/时间轴会同时请求，
      // 同步互相打断，用户看到的就是"同步时间不对/一直在同步"。
      requestUsageDataSyncAfterPermission(ref);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_checked || _usageOk) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final accent = theme.brightness == Brightness.dark
        ? const Color(0xFFFFB86B)
        : const Color(0xFF9A5B00);

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      padding: const EdgeInsets.fromLTRB(14, 13, 12, 12),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        border: Border.all(color: accent.withValues(alpha: 0.26)),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.shield_outlined, size: 18, color: accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '开启「使用情况访问」后自动开始记录',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '这是记录使用时间唯一必需的权限，读取的是系统自己的'
                      '前台应用记录，不涉及屏幕内容。授权返回后立即同步。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        height: 1.45,
                        color: accent.withValues(alpha: 0.86),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: () =>
                    ref.read(usageStatsServiceProvider).requestPermission(),
                style: TextButton.styleFrom(
                  foregroundColor: accent,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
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
          const SizedBox(height: 10),
          // 明确说明无障碍是可选的，避免用户看到设置页里的开关以为漏了东西
          Text(
            '「无障碍服务」为可选增强，未开启时自动改用系统事件流记录，'
            '不影响统计结果。',
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 11,
              height: 1.4,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
            ),
          ),
        ],
      ),
    );
  }
}
