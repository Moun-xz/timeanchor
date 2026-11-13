import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/services/accessibility_service.dart';
import '../../core/services/usage_stats_service.dart';
import '../../core/theme/app_theme.dart';

/// 首次启动引导（三页）。
///
/// 产品最强的卖点「目标窗口内的秒级切换记录」是无形的——新用户第一次
/// 打开时看不到任何历史数据，也没有人告诉他和系统自带统计的区别，
/// 很容易当成又一个计时器然后卸载。这三页用 30 秒讲清产品叙事，
/// 并把两项必要权限的引导前置（之后由权限横幅兜底）。
///
/// 只在首启出现一次（onboarding_done_v1 标记），权限可跳过后随时在
/// 设置页开启。
class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});

  /// 完成/跳过时写入的标记 key
  static const _doneKey = 'onboarding_done_v1';

  /// 是否需要展示引导（读取失败一律当作不需要，绝不阻塞启动）。
  static Future<bool> shouldShow() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return !(prefs.getBool(_doneKey) ?? false);
    } catch (_) {
      return false;
    }
  }

  /// 标记已完成，之后不再弹出。
  static Future<void> markDone() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_doneKey, true);
    } catch (_) {
      // 写不进去下次会再弹一次，无伤大雅
    }
  }

  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage> {
  final _controller = PageController();
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    await OnboardingPage.markDone();
    if (mounted) Navigator.of(context).pop();
  }

  void _next() {
    if (_page < 2) {
      _controller.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } else {
      _finish();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            // 顶部：跳过
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _finish,
                child: Text(
                  '跳过',
                  style: TextStyle(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
                  ),
                ),
              ),
            ),
            Expanded(
              child: PageView(
                controller: _controller,
                onPageChanged: (i) => setState(() => _page = i),
                children: const [
                  _IntroPage(),
                  _PermissionPage(),
                  _StartPage(),
                ],
              ),
            ),
            // 底部：圆点指示器 + 主按钮
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(3, (i) {
                      final active = i == _page;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        width: active ? 22 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color:
                              active ? primary : primary.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton(
                      onPressed: _next,
                      style: FilledButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        _page == 2 ? '开始使用' : '下一步',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 引导页统一骨架：图标 + 标题 + 正文
class _IntroPage extends StatelessWidget {
  const _IntroPage();

  @override
  Widget build(BuildContext context) {
    return const _OnboardingBody(
      icon: Icons.anchor_outlined,
      title: '把「专注」变成看得见的数据',
      paragraphs: [
        '坐下来学了四个小时，离开时却说不清做了什么——\n'
            '系统自带的屏幕时间只告诉你「今天用了 6 小时手机」，'
            '回答不了「我本该专注的这段时间里，切出去过几次、被什么切走」。',
        '时光锚按你设定的目标记录：在目标窗口内，'
            '每一次应用切换都被精确到秒地记下来，'
            '结束后生成一份只属于这段时间的诊断。',
      ],
    );
  }
}

class _PermissionPage extends ConsumerWidget {
  const _PermissionPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Icon(Icons.verified_user_outlined,
              size: 64, color: AppTheme.primaryColor),
          const SizedBox(height: 24),
          Text(
            '只需开启一项权限',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Text(
            '以下权限仅用于记录应用切换与使用时长，'
            '不读取任何屏幕内容。所有数据只保存在你的手机上。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
              height: 1.6,
            ),
          ),
          const SizedBox(height: 28),
          _PermissionCard(
            icon: Icons.query_stats_outlined,
            title: '使用情况访问',
            subtitle: '读取系统的前台应用记录（时间轴、统计与目标记录都靠它）',
            buttonText: '去开启',
            onTap: () =>
                ref.read(usageStatsServiceProvider).requestPermission(),
          ),
          const SizedBox(height: 12),
          // 无障碍放在后面并明确标「可选」：它在不少系统上会被自动关闭，
          // 当成必修项只会让用户每次进来都要重开一遍，而记录本身并不依赖它。
          _PermissionCard(
            icon: Icons.accessibility_new_outlined,
            title: '无障碍服务',
            subtitle: '可选：让目标记录更快落库，不开也能正常统计',
            buttonText: '开启',
            optional: true,
            onTap: () => AccessibilityService.openSettings(),
          ),
          const SizedBox(height: 12),
          Text(
            '可以稍后再开——只有「使用情况访问」是必需的，'
            '权限横幅会一直提醒，设置页里也随时能开。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
            ),
          ),
        ],
      ),
    );
  }
}

class _StartPage extends StatelessWidget {
  const _StartPage();

  @override
  Widget build(BuildContext context) {
    return const _OnboardingBody(
      icon: Icons.flag_outlined,
      title: '从第一个目标开始',
      paragraphs: [
        '进入「目标」页，设定一段时间和意图，比如「写两小时课程论文」。\n\n'
            '这段时间里的每一次切出去都会被记录，'
            '结束后你会看到：专注了多久、分心几次、被什么切走，'
            '还能让 AI 帮你生成一份针对性复盘。',
      ],
    );
  }
}

class _OnboardingBody extends StatelessWidget {
  const _OnboardingBody({
    required this.icon,
    required this.title,
    required this.paragraphs,
  });

  final IconData icon;
  final String title;
  final List<String> paragraphs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  AppTheme.primaryColor,
                  AppTheme.primaryColor.withValues(alpha: 0.7),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(28),
            ),
            child: Icon(icon, size: 48, color: Colors.white),
          ),
          const SizedBox(height: 28),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 16),
          for (final p in paragraphs) ...[
            Text(
              p,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                height: 1.7,
              ),
            ),
            const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.buttonText,
    required this.onTap,
    this.optional = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String buttonText;
  final VoidCallback onTap;

  /// 可选项：标题旁挂一个「可选」标签，边框和按钮都弱化一档
  final bool optional;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = optional
        ? theme.colorScheme.onSurface.withValues(alpha: 0.55)
        : AppTheme.primaryColor;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.outline
              .withValues(alpha: optional ? 0.1 : 0.15),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 26, color: accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (optional) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          '可选',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            height: 1.3,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: onTap,
            style: OutlinedButton.styleFrom(
              foregroundColor: accent,
              side: BorderSide(color: accent.withValues(alpha: 0.4)),
              visualDensity: VisualDensity.compact,
            ),
            child: Text(buttonText),
          ),
        ],
      ),
    );
  }
}
