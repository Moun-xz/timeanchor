import 'package:flutter/material.dart';

/// 设计基座。
///
/// 改造原则：
/// 1. 品牌主色不变（紫色系），但把「稀释成浅紫」的用法收敛成明确的三档
///    [primaryColor] / [primaryDeep] / [primarySoft]，避免到处都是 alpha 0.1 的雾面卡片；
/// 2. 背景由偏紫的 #F0F2FF 改为中性冷白 [bgColor]，让白色卡片真正浮起来；
/// 3. 移除 google_fonts 运行时依赖——它会在首帧去 Google 服务器取字体，
///    国内网络下取不到会退回默认字体并拖慢启动，这里改用系统字体栈；
/// 4. 所有圆角、间距、阴影统一走 [radiusX] / [sX] / [shadowX]，不再各页自己写数值。
class AppTheme {
  AppTheme._();

  // ===== 品牌色 =====
  static const Color primaryColor = Color(0xFF6C63FF);
  static const Color primaryDeep = Color(0xFF4B44C7); // 文字强调、图标
  static const Color primarySoft = Color(0xFFEDEBFF); // 浅底、选中态
  static const Color secondaryColor = Color(0xFF2E9E82);
  static const Color accentColor = Color(0xFFFF6B6B);

  // ===== 中性色 =====
  static const Color bgColor = Color(0xFFF7F8FC); // 页面底色
  static const Color surfaceColor = Color(0xFFFFFFFF); // 卡片
  static const Color borderColor = Color(0xFFECEEF6); // 细分隔线 / 卡片描边
  static const Color textPrimary = Color(0xFF16182B);
  static const Color textSecondary = Color(0xFF6B7280);
  static const Color textTertiary = Color(0xFF9CA3AF);

  // ===== 标签颜色 =====
  static const Color tagStudy = Color(0xFF3B7DD8);
  static const Color tagWork = Color(0xFF6C4DFF);
  static const Color tagEntertain = Color(0xFFE8643C);
  static const Color tagRest = Color(0xFF2E9E5B);
  static const Color tagSocial = Color(0xFFD93F76);
  static const Color tagShopping = Color(0xFFD99500);
  static const Color tagExercise = Color(0xFF0097B2);
  static const Color tagOther = Color(0xFF6B7280);

  // ===== 语义化状态颜色 =====
  static const Color successColor = Color(0xFF1F9D63);
  static const Color warningColor = Color(0xFFE07B39);
  static const Color errorColor = Color(0xFFE5484D);
  static const Color infoColor = Color(0xFF3B82F6);

  // ===== 圆角 =====
  static const double radiusSm = 12;
  static const double radiusMd = 16;
  static const double radiusLg = 20;

  // ===== 间距（8pt 栅格） =====
  static const double s4 = 4;
  static const double s8 = 8;
  static const double s12 = 12;
  static const double s16 = 16;
  static const double s20 = 20;
  static const double s24 = 24;

  // ===== 阴影（极轻，靠描边而不是阴影做层次） =====
  static const List<BoxShadow> shadowSm = [
    BoxShadow(color: Color(0x0A1B1F3B), blurRadius: 8, offset: Offset(0, 2)),
  ];
  static const List<BoxShadow> shadowMd = [
    BoxShadow(color: Color(0x121B1F3B), blurRadius: 18, offset: Offset(0, 6)),
  ];

  /// 中文优先的系统字体栈：不再依赖运行时下载。
  static const List<String> _fontFallback = <String>[
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Source Han Sans SC',
    'PingFang SC',
    'HarmonyOS Sans SC',
    'Microsoft YaHei',
  ];

  // ===== 浅色主题 =====
  static ThemeData get lightTheme {
    final scheme = ColorScheme.fromSeed(
      seedColor: primaryColor,
      brightness: Brightness.light,
      primary: primaryColor,
      secondary: secondaryColor,
      surface: surfaceColor,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      fontFamilyFallback: _fontFallback,
    );

    return base.copyWith(
      scaffoldBackgroundColor: bgColor,
      textTheme: _buildTextTheme(base.textTheme, textPrimary),
      dividerTheme: const DividerThemeData(
        color: borderColor,
        thickness: 1,
        space: 1,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          side: const BorderSide(color: borderColor, width: 1),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surfaceColor,
        elevation: 0,
        height: 72,
        indicatorColor: primarySoft,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: primaryDeep,
            );
          }
          return const TextStyle(fontSize: 12, color: textTertiary);
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 24,
            color: selected ? primaryDeep : textTertiary,
          );
        }),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: bgColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: textPrimary,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        iconTheme: IconThemeData(color: textPrimary),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: bgColor,
        selectedColor: primarySoft,
        labelStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        side: const BorderSide(color: borderColor),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: s20),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusSm),
          ),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primaryDeep,
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceColor,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: s16,
          vertical: s12 + 2,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: primaryColor, width: 1.5),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfaceColor,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
        ),
        titleTextStyle: const TextStyle(
          color: textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: const TextStyle(
          color: textSecondary,
          fontSize: 14,
          height: 1.6,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: textPrimary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
        contentTextStyle: const TextStyle(fontSize: 13, color: Colors.white),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: surfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
    );
  }

  // ===== 深色主题 =====
  static ThemeData get darkTheme {
    final scheme = ColorScheme.fromSeed(
      seedColor: primaryColor,
      brightness: Brightness.dark,
      primary: const Color(0xFF9D8FFF),
      secondary: const Color(0xFF5ECDB0),
      surface: const Color(0xFF1A1D2E),
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      fontFamilyFallback: _fontFallback,
    );

    return base.copyWith(
      scaffoldBackgroundColor: const Color(0xFF0F1117),
      textTheme: _buildTextTheme(base.textTheme, const Color(0xFFE2E8F0)),
      dividerTheme: const DividerThemeData(
        color: Color(0xFF262A3D),
        thickness: 1,
        space: 1,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: const Color(0xFF1A1D2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          side: const BorderSide(color: Color(0xFF262A3D), width: 1),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xFF1A1D2E),
        elevation: 0,
        height: 72,
        indicatorColor: const Color(0xFF9D8FFF).withValues(alpha: 0.18),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF0F1117),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: Color(0xFFE2E8F0),
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        iconTheme: IconThemeData(color: Color(0xFFE2E8F0)),
      ),
    );
  }

  /// 统一文字层级：标题更重、正文行高更高，避免各页面各写一套。
  static TextTheme _buildTextTheme(TextTheme base, Color color) {
    return base
        .copyWith(
          headlineSmall: base.headlineSmall?.copyWith(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
          ),
          titleLarge: base.titleLarge?.copyWith(
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
          titleMedium: base.titleMedium?.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
          bodyLarge: base.bodyLarge?.copyWith(fontSize: 15, height: 1.55),
          bodyMedium: base.bodyMedium?.copyWith(fontSize: 14, height: 1.55),
          bodySmall: base.bodySmall?.copyWith(fontSize: 12, height: 1.5),
          labelLarge: base.labelLarge?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        )
        .apply(bodyColor: color, displayColor: color);
  }
}
