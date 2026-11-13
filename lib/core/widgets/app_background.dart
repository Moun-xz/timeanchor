import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// 全 App 共用的页面背景。
///
/// 深色：深海蓝/靛蓝渐变 + 冷色光斑；
/// 浅色：雾白/浅蓝紫渐变 + 同色系弱光斑。
///
/// 之前浅色模式下这里直接 `return child`，而 Scaffold 又是透明的，
/// 结果透出 FlutterView 的纯黑底：白卡片 + 黑背景 + 深色标题，
/// 页头和分组标题几乎看不见。浅色也必须铺一层真正的背景。
class AppBackground extends StatelessWidget {
  const AppBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? const [
                  AppTheme.darkBg,
                  AppTheme.darkBgMid,
                  AppTheme.darkBgEnd,
                ]
              : const [
                  Color(0xFFF8F9FF),
                  Color(0xFFEEF2FF),
                  Color(0xFFF7F3FF),
                ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 右上蓝紫光晕
          Positioned(
            top: -180,
            right: -120,
            width: 520,
            height: 520,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    AppTheme.primaryColor
                        .withValues(alpha: isDark ? 0.30 : 0.12),
                    AppTheme.primaryColor.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
          // 左下青色微光，避免整屏只有一种紫
          Positioned(
            bottom: -220,
            left: -180,
            width: 520,
            height: 520,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    AppTheme.secondaryColor
                        .withValues(alpha: isDark ? 0.12 : 0.09),
                    AppTheme.secondaryColor.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
          // 极淡网格，增加“科技面板”的秩序感。
          // 浅色下改用品牌色低透明度，白线在白底上等于没有。
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _GridPainter(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.028)
                      : AppTheme.primaryColor.withValues(alpha: 0.035),
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    const step = 48.0;
    for (var x = 0.0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (var y = 0.0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter oldDelegate) =>
      oldDelegate.color != color;
}
