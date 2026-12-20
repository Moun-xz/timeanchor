import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

/// 悬浮式底部导航：玻璃面板 + 中央「小智」渐变圆钮。
///
/// 深色是深蓝玻璃，浅色是白色磨砂；中央按钮两种模式都保留品牌渐变，
/// 但文字/选中底色必须跟着主题走，否则浅色下会出现“白底白字”。
class AppBottomNav extends StatelessWidget {
  const AppBottomNav({
    super.key,
    required this.currentIndex,
    required this.onTap,
  });

  // 面板、底边距、中央按钮上浮量和内容间距。
  static const double _height = 78;
  static const double _margin = 8;
  static const double _lift = 16;
  static const double clearance = _height + _margin + _lift + 6;

  final int currentIndex;
  final ValueChanged<int> onTap;

  static const _items = <({IconData icon, String label})>[
    (icon: Icons.flag_rounded, label: '目标'),
    (icon: Icons.timeline_rounded, label: '时间轴'),
    (icon: Icons.auto_awesome_rounded, label: '小智'),
    (icon: Icons.bar_chart_rounded, label: '统计'),
    (icon: Icons.settings_rounded, label: '设置'),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final panelColor =
        isDark ? const Color(0xE6141E46) : const Color(0xF5FFFFFF);
    final borderColor =
        isDark ? Colors.white.withValues(alpha: 0.10) : const Color(0xFFE1E6F5);

    return Padding(
      padding: EdgeInsets.fromLTRB(14, 0, 14, _margin + bottom),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(
            height: _height + _lift,
            child: Stack(fit: StackFit.expand, children: [
              Positioned.fill(
                  top: _lift,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: panelColor,
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(color: borderColor),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black
                              .withValues(alpha: isDark ? 0.38 : 0.12),
                          blurRadius: 26,
                          offset: const Offset(0, 10),
                        ),
                        BoxShadow(
                          color: AppTheme.primaryColor
                              .withValues(alpha: isDark ? 0.10 : 0.08),
                          blurRadius: 24,
                          spreadRadius: -8,
                        ),
                      ],
                    ),
                  )),
              Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(28),
                // 中央小智按钮要浮出面板上沿，不能在这里裁掉。
                clipBehavior: Clip.none,
                child: Row(
                  children: [
                    _NavItem(
                      item: _items[0],
                      selected: currentIndex == 0,
                      onTap: () => _select(context, 0),
                    ),
                    _NavItem(
                      item: _items[1],
                      selected: currentIndex == 1,
                      onTap: () => _select(context, 1),
                    ),
                    _CenterItem(
                      item: _items[2],
                      selected: currentIndex == 2,
                      onTap: () => _select(context, 2),
                    ),
                    _NavItem(
                      item: _items[3],
                      selected: currentIndex == 3,
                      onTap: () => _select(context, 3),
                    ),
                    _NavItem(
                      item: _items[4],
                      selected: currentIndex == 4,
                      onTap: () => _select(context, 4),
                    ),
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  void _select(BuildContext context, int index) {
    if (index == currentIndex) return;
    HapticFeedback.selectionClick();
    onTap(index);
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final ({IconData icon, String label}) item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selectedColor =
        isDark ? const Color(0xFFC9C4FF) : AppTheme.primaryDeep;
    final idleColor =
        isDark ? AppTheme.textOnDarkSecondary : AppTheme.textSecondary;
    final color = selected ? selectedColor : idleColor;

    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        label: item.label,
        excludeSemantics: true,
        onTap: onTap,
        child: Padding(
            padding: const EdgeInsets.only(top: AppBottomNav._lift),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(18),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    width: 42,
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected
                          ? AppTheme.primaryColor
                              .withValues(alpha: isDark ? 0.22 : 0.10)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(
                        color: selected
                            ? AppTheme.primaryColor
                                .withValues(alpha: isDark ? 0.32 : 0.18)
                            : Colors.transparent,
                      ),
                    ),
                    child: AnimatedScale(
                      scale: selected ? 1.1 : 1,
                      duration: Duration(
                          milliseconds: MediaQuery.disableAnimationsOf(context)
                              ? 0
                              : 200),
                      curve: Curves.easeOutBack,
                      child: Icon(item.icon, size: 20, color: color),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    item.label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: color,
                    ),
                  ),
                ],
              ),
            )),
      ),
    );
  }
}

class _CenterItem extends StatelessWidget {
  const _CenterItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final ({IconData icon, String label}) item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final labelColor = isDark ? const Color(0xFFC9C4FF) : AppTheme.primaryDeep;

    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        label: item.label,
        excludeSemantics: true,
        onTap: onTap,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: SizedBox(
            height: AppBottomNav._height + AppBottomNav._lift,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                // 圆钮浮在面板上沿，标签固定在面板内部底端。
                // 旧实现把标签也向上 translate，结果在小屏/手势导航条上
                // 被裁掉一半，只剩一个“小”字露在屏幕最底部。
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutBack,
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: AppTheme.primaryGradient,
                        border: Border.all(
                          color: Colors.white
                              .withValues(alpha: selected ? 0.38 : 0.20),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: AppTheme.primaryColor
                                .withValues(alpha: selected ? 0.42 : 0.28),
                            blurRadius: selected ? 22 : 14,
                            spreadRadius: selected ? 2 : 0,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Icon(
                        item.icon,
                        size: 24,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 7,
                  left: 0,
                  right: 0,
                  child: Text(
                    item.label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: selected
                          ? labelColor
                          : (isDark
                              ? AppTheme.textOnDarkSecondary
                              : AppTheme.textSecondary),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
