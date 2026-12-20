import 'package:flutter/material.dart';

/// 时光锚设计基座。
///
/// 新一轮视觉方向：深海蓝 / 靛蓝渐变、蓝紫强调色、玻璃拟态卡片。
/// 所有页面只依赖这里的语义色、圆角和文字层级，避免各页各写一套。
class AppTheme {
  AppTheme._();

  // ===== 品牌色 =====
  static const Color primaryColor = Color(0xFF625BFF);
  static const Color primaryDeep = Color(0xFF4B44C7);
  static const Color primarySoft = Color(0xFFEDEBFF);
  static const Color secondaryColor = Color(0xFF75A7FF);
  static const Color accentColor = Color(0xFF9D8FFF);

  // ===== 深色底 =====
  static const Color darkBg = Color(0xFF0B1030);
  static const Color darkBgMid = Color(0xFF101A4C);
  static const Color darkBgEnd = Color(0xFF1B2472);
  static const Color darkSurface = Color(0xFF172252);
  static const Color darkSurfaceHigh = Color(0xFF1E2C63);
  static const Color darkBorder = Color(0x1FFFFFFF); // 白色 12%
  static const Color darkBorderSoft = Color(0x12FFFFFF); // 白色 7%

  // ===== 浅色底（保留浅色模式） =====
  static const Color bgColor = Color(0xFFF5F7FF);
  static const Color surfaceColor = Color(0xFFFFFFFF);
  static const Color borderColor = Color(0xFFE7EAF7);
  static const Color textPrimary = Color(0xFF111A3A);
  static const Color textSecondary = Color(0xFF5F6B8F);
  static const Color textTertiary = Color(0xFF98A1BE);

  // ===== 深色文字 =====
  static const Color textOnDark = Color(0xFFF4F6FF);
  static const Color textOnDarkSecondary = Color(0xFFA9B9E8);
  static const Color textOnDarkTertiary = Color(0xFF7183B6);

  // ===== 标签颜色 =====
  static const Color tagStudy = Color(0xFF5B9CFF);
  static const Color tagWork = Color(0xFF8B84FF);
  static const Color tagEntertain = Color(0xFFFF8A6B);
  static const Color tagRest = Color(0xFF62E6A7);
  static const Color tagSocial = Color(0xFFFF7FA8);
  static const Color tagShopping = Color(0xFFFFC15E);
  static const Color tagExercise = Color(0xFF57D6D0);
  static const Color tagOther = Color(0xFF8B9AC8);

  // ===== 语义化状态颜色 =====
  static const Color successColor = Color(0xFF62E6A7);
  static const Color warningColor = Color(0xFFFFC15E);
  static const Color errorColor = Color(0xFFFF7A7A);
  static const Color infoColor = Color(0xFF75A7FF);

  /// 浅色背景上的状态色。
  ///
  /// 深色模式那套荧光绿/亮蓝是为深底选的；直接放到白卡片上，
  /// “已授权”“已完成”这些 11–13px 小字会糊成一片浅色。
  static Color successInk(Brightness brightness) =>
      brightness == Brightness.dark ? successColor : const Color(0xFF0B7A53);

  static Color warningInk(Brightness brightness) =>
      brightness == Brightness.dark ? warningColor : const Color(0xFF9A5B00);

  static Color errorInk(Brightness brightness) =>
      brightness == Brightness.dark ? errorColor : const Color(0xFFB3261E);

  static Color secondaryInk(Brightness brightness) =>
      brightness == Brightness.dark ? secondaryColor : const Color(0xFF2F6BDB);

  static Color accentInk(Brightness brightness) =>
      brightness == Brightness.dark ? accentColor : primaryDeep;

  // ===== 圆角 =====
  static const double radiusSm = 12;
  static const double radiusMd = 18;
  static const double radiusLg = 24;

  // ===== 间距（8pt 栅格） =====
  static const double s4 = 4;
  static const double s8 = 8;
  static const double s12 = 12;
  static const double s16 = 16;
  static const double s20 = 20;
  static const double s24 = 24;

  // ===== 阴影 =====
  static const List<BoxShadow> shadowSm = [
    BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 4)),
  ];
  static const List<BoxShadow> shadowMd = [
    BoxShadow(color: Color(0x4D000000), blurRadius: 28, offset: Offset(0, 10)),
  ];

  /// 主按钮/中心 AI 按钮的蓝紫渐变。
  static const LinearGradient primaryGradient = LinearGradient(
    colors: [Color(0xFF7B6CFF), Color(0xFF4F7DFF)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient heroGradient = LinearGradient(
    colors: [Color(0xFF5D50E8), Color(0xFF3446C9)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  /// 中文优先的系统字体栈：不依赖运行时下载。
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
      secondary: const Color(0xFF4F7DFF),
      surface: surfaceColor,
    ).copyWith(
      onPrimary: Colors.white,
      onSurface: textPrimary,
      onSurfaceVariant: textSecondary,
      surfaceContainerHighest: const Color(0xFFEDF0FA),
      surfaceContainerHigh: const Color(0xFFF1F3FC),
      surfaceContainer: const Color(0xFFF6F7FD),
      outline: const Color(0xFFCBD2E6),
      outlineVariant: borderColor,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      fontFamilyFallback: _fontFallback,
      // 移动端标准密度 + 柔和水波纹：触感更「软」，不做桌面端的紧凑压排
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
    );

    return base.copyWith(
      scaffoldBackgroundColor: bgColor,
      textTheme: _buildTextTheme(base.textTheme, textPrimary),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: s16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
        iconColor: textSecondary,
      ),
      dividerTheme: const DividerThemeData(
        color: borderColor,
        thickness: 1,
        space: 1,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: surfaceColor,
        shadowColor: const Color(0x140B1030),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          side: const BorderSide(color: borderColor, width: 1),
        ),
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
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(horizontal: s20),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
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
        fillColor: const Color(0xFFF7F8FE),
        hintStyle: const TextStyle(color: textTertiary),
        labelStyle: const TextStyle(color: textSecondary),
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
      chipTheme: ChipThemeData(
        backgroundColor: const Color(0xFFF1F3FC),
        selectedColor: primaryColor.withValues(alpha: 0.12),
        labelStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          color: textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
        secondaryLabelStyle: const TextStyle(
            fontFamilyFallback: _fontFallback, color: textPrimary),
        side: const BorderSide(color: borderColor),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        // 标签是高频点按目标：加大内边距，指尖不需要精确瞄准（触感高度由 padding 撑起）
        padding: const EdgeInsets.symmetric(horizontal: s12, vertical: s8),
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfaceColor,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
        ),
        titleTextStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          color: textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          color: textSecondary,
          fontSize: 14,
          height: 1.6,
        ),
        actionsPadding: const EdgeInsets.fromLTRB(s16, 0, s16, s12),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: textPrimary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
        contentTextStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          fontSize: 14,
          height: 1.4,
          color: Colors.white,
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: surfaceColor,
        modalBackgroundColor: surfaceColor,
        clipBehavior: Clip.antiAlias,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        // 顶部大圆角：底部弹窗不再是一块生硬的直角板
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(radiusLg)),
        ),
        showDragHandle: true,
        dragHandleColor: Color(0xFFD7DCEC),
        dragHandleSize: Size(40, 4),
      ),
      navigationBarTheme: const NavigationBarThemeData(
        backgroundColor: surfaceColor,
        indicatorColor: primarySoft,
        elevation: 0,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: primaryColor,
        linearTrackColor: Color(0xFFE4E8F6),
      ),
    );
  }

  // ===== 深色主题（默认） =====
  static ThemeData get darkTheme {
    final scheme = ColorScheme.fromSeed(
      seedColor: primaryColor,
      brightness: Brightness.dark,
    ).copyWith(
      primary: const Color(0xFF8B84FF),
      onPrimary: Colors.white,
      secondary: const Color(0xFF75A7FF),
      onSecondary: const Color(0xFF07102E),
      tertiary: successColor,
      surface: darkSurface,
      surfaceContainer: const Color(0xFF141E46),
      surfaceContainerHigh: darkSurfaceHigh,
      surfaceContainerHighest: const Color(0xFF253468),
      onSurface: textOnDark,
      onSurfaceVariant: textOnDarkSecondary,
      error: errorColor,
      onError: Colors.white,
      outline: const Color(0xFF3C4D86),
      outlineVariant: darkBorder,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      fontFamilyFallback: _fontFallback,
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
    );

    return base.copyWith(
      scaffoldBackgroundColor: darkBg,
      textTheme: _buildTextTheme(base.textTheme, textOnDark),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: s16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
        iconColor: textOnDarkSecondary,
      ),
      dividerTheme: const DividerThemeData(
        color: darkBorderSoft,
        thickness: 1,
        space: 1,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: const Color(0xE6172252),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          side: const BorderSide(color: darkBorder, width: 1),
        ),
        shadowColor: Colors.black.withValues(alpha: 0.35),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: textOnDark,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        iconTheme: IconThemeData(color: textOnDark),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primaryColor,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(horizontal: s20),
          elevation: 0,
          shadowColor: primaryColor.withValues(alpha: 0.45),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: const Color(0xFFB9B3FF),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF1A2757),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: s16,
          vertical: s12 + 2,
        ),
        hintStyle: const TextStyle(color: textOnDarkTertiary),
        labelStyle: const TextStyle(color: textOnDarkSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: darkBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: darkBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: Color(0xFF9A92FF), width: 1.5),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: Colors.white.withValues(alpha: 0.06),
        selectedColor: primaryColor.withValues(alpha: 0.28),
        disabledColor: Colors.white.withValues(alpha: 0.03),
        labelStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          color: textOnDarkSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
        secondaryLabelStyle: const TextStyle(
            fontFamilyFallback: _fontFallback, color: textOnDark),
        side: const BorderSide(color: darkBorder),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        // 与浅色主题一致：宽松内边距
        padding: const EdgeInsets.symmetric(horizontal: s12, vertical: s8),
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: const Color(0xFF141E46),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
        ),
        titleTextStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          color: textOnDark,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          color: textOnDarkSecondary,
          fontSize: 14,
          height: 1.6,
        ),
        actionsPadding: const EdgeInsets.fromLTRB(s16, 0, s16, s12),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF1E2C63),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
        contentTextStyle: const TextStyle(
          fontFamilyFallback: _fontFallback,
          fontSize: 14,
          height: 1.4,
          color: textOnDark,
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Color(0xFF141E46),
        modalBackgroundColor: Color(0xFF141E46),
        clipBehavior: Clip.antiAlias,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(radiusLg)),
        ),
        showDragHandle: true,
        dragHandleColor: Color(0xFF33407A),
        dragHandleSize: Size(40, 4),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xFF141E46),
        indicatorColor: primaryColor.withValues(alpha: 0.22),
        elevation: 0,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: Color(0xFF8B84FF),
        linearTrackColor: Color(0xFF23305F),
      ),
    );
  }

  /// 统一文字层级：标题更重、正文行高更高。
  /// 中文的小号标注（10–12px）给 1.35 行高，避免挤成一团；
  /// 正文 1.5+ 行高是中文舒适阅读的下限。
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
            fontWeight: FontWeight.w700,
          ),
          titleMedium: base.titleMedium?.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
          titleSmall: base.titleSmall?.copyWith(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
          bodyLarge: base.bodyLarge?.copyWith(fontSize: 15, height: 1.55),
          bodyMedium: base.bodyMedium?.copyWith(fontSize: 14, height: 1.55),
          bodySmall: base.bodySmall?.copyWith(fontSize: 12, height: 1.5),
          labelLarge: base.labelLarge?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
          labelMedium: base.labelMedium?.copyWith(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            height: 1.35,
          ),
          labelSmall: base.labelSmall?.copyWith(
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            height: 1.35,
          ),
        )
        .apply(bodyColor: color, displayColor: color);
  }
}
