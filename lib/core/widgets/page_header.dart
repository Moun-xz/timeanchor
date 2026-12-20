import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../services/usage_sync_coordinator.dart';
import '../theme/app_theme.dart';

/// 五个主页面共用同一套标题、副标题与右侧操作区。
class AppPageHeader extends StatelessWidget {
  const AppPageHeader({
    super.key,
    required this.title,
    required this.subtitle,
    this.actions = const [],
  });

  final String title;
  final String subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 16, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(width: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: actions,
            ),
          ],
        ],
      ),
    );
  }
}

class AppHeaderButton extends StatelessWidget {
  const AppHeaderButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color = AppTheme.primaryColor,
    this.filled = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color color;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: tooltip,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          gradient: filled ? AppTheme.primaryGradient : null,
          color: filled
              ? null
              : (isDark
                  ? Colors.white.withValues(alpha: 0.06)
                  : color.withValues(alpha: 0.09)),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: filled
                ? Colors.white.withValues(alpha: 0.22)
                : (isDark
                    ? Colors.white.withValues(alpha: 0.10)
                    : color.withValues(alpha: 0.10)),
          ),
          boxShadow: filled
              ? [
                  BoxShadow(
                    color: AppTheme.primaryColor.withValues(alpha: 0.38),
                    blurRadius: 16,
                    offset: const Offset(0, 5),
                  ),
                ]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(13),
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(13),
            child: Icon(
              icon,
              size: 20,
              color: onPressed == null
                  ? Theme.of(context).disabledColor
                  : filled
                      ? Colors.white
                      : (isDark
                          ? AppTheme.textOnDarkSecondary
                          : color == AppTheme.warningColor
                              ? AppTheme.warningInk(Brightness.light)
                              : color),
            ),
          ),
        ),
      ),
    );
  }
}

class SyncStatusPill extends ConsumerWidget {
  const SyncStatusPill({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(usageSyncStateProvider);
    final theme = Theme.of(context);
    final (label, color, icon) = switch (state.phase) {
      UsageSyncPhase.syncing => (
          '同步中',
          theme.colorScheme.primary,
          Icons.sync_rounded,
        ),
      UsageSyncPhase.success => (
          state.lastSuccessAt == null
              ? '已同步'
              : '已同步 ${DateFormat('HH:mm').format(state.lastSuccessAt!)}',
          AppTheme.successInk(theme.brightness),
          Icons.cloud_done_rounded,
        ),
      UsageSyncPhase.error => (
          '同步失败',
          theme.colorScheme.error,
          Icons.error_outline_rounded,
        ),
      UsageSyncPhase.idle => (
          state.message ?? '等待同步',
          theme.colorScheme.onSurface.withValues(alpha: 0.55),
          Icons.schedule_rounded,
        ),
    };

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 9 : 11,
        vertical: compact ? 5 : 7,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.isSyncing)
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: color,
              ),
            )
          else
            Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: compact ? 10.5 : 11.5,
            ),
          ),
        ],
      ),
    );
  }
}

class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.action,
  });

  final IconData icon;
  final String title;
  final String description;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(
                icon,
                size: 30,
                color: theme.colorScheme.primary.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              description,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                height: 1.55,
              ),
            ),
            if (action != null) ...[
              const SizedBox(height: 18),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
