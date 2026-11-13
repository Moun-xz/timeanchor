import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// 专注率的分级。
///
/// 这个枚举存在的唯一目的：**同一件事只能有一套阈值**。
/// 之前四个页面各写各的——
/// - 复盘页：≥0.8 绿 / ≥0.6 橙 / 否则红
/// - 历史页：≥0.7 绿 / ≥0.4 橙 / 否则红
/// - 分享卡：≥0.8 / ≥0.6
///
/// 结果同一个 65% 的专注率，在复盘页是「良好」、在历史页是「中等」，
/// 用户对着两张截图会以为哪里算错了。
///
/// 取 0.8 / 0.6 作为分界：0.8 表示大部分时间在做有效的事，
/// 0.6 是「过半天有效」，再低就说明分心占比过高了。
enum FocusLevel {
  /// 专注良好
  excellent,

  /// 一般
  moderate,

  /// 专注不足
  poor;

  static FocusLevel of(double rate) {
    if (rate >= 0.8) return FocusLevel.excellent;
    if (rate >= 0.6) return FocusLevel.moderate;
    return FocusLevel.poor;
  }

  /// 界面主色（深色主题下的荧光语义色，用于填充/描边）
  Color get color {
    switch (this) {
      case FocusLevel.excellent:
        return AppTheme.successColor;
      case FocusLevel.moderate:
        return AppTheme.warningColor;
      case FocusLevel.poor:
        return AppTheme.errorColor;
    }
  }

  /// 文字/图标色。
  ///
  /// [color] 是为深色底选的荧光色，直接当文字色印在白卡片上对比度只有
  /// 1.4:1 左右（浅色模式下那句专注率基本看不见）。这里按主题亮度换成
  /// 深色版本，填充与描边仍用 [color]。
  Color ink(Brightness brightness) {
    switch (this) {
      case FocusLevel.excellent:
        return AppTheme.successInk(brightness);
      case FocusLevel.moderate:
        return AppTheme.warningInk(brightness);
      case FocusLevel.poor:
        return AppTheme.errorInk(brightness);
    }
  }

  /// 一句话评价，用于复盘建议等需要文案的地方
  String get comment {
    switch (this) {
      case FocusLevel.excellent:
        return '专注度很高，保持这个节奏。';
      case FocusLevel.moderate:
        return '专注度一般，可以试着减少中途切 App 的次数。';
      case FocusLevel.poor:
        return '分心占比偏高，建议下次目标前先关掉容易走神的应用。';
    }
  }
}
