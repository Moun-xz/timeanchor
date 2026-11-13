import '../constants/app_constants.dart';

/// 时间格式化扩展方法
extension TimeFormatter on int {
  /// 格式化时长（毫秒转可读字符串）
  ///
  /// 示例:
  /// - 60000 → "1 分钟"
  /// - 3600000 → "1 小时 0 分钟"
  /// - 5400000 → "1 小时 30 分钟"
  String formatDuration() {
    if (this <= 0) return '0 分钟';
    // 原来 1–59 秒会显示成「0 分钟」，在活动记录里看起来像没记上。
    if (this < DurationConstants.millisecondsPerMinute) return '不足 1 分钟';

    final minutes = this ~/ DurationConstants.millisecondsPerMinute;
    if (minutes < 60) return '$minutes 分钟';

    final hours = minutes ~/ DurationConstants.minutesPerHour;
    final remainingMinutes = minutes % DurationConstants.minutesPerHour;
    return '$hours 小时 $remainingMinutes 分钟';
  }

  /// 格式化时间戳为 HH:MM 格式
  ///
  /// 示例:
  /// - 3600000 → "01:00" (凌晨1点)
  /// - 5400000 → "01:30" (凌晨1点30分)
  String formatTime() {
    final dt = DateTime.fromMillisecondsSinceEpoch(this);
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  /// 紧凑时长，用于图表刻度、chip、圆环中心等空间受限的位置。
  ///
  /// 全项目此前有 5 种写法（`3h26m`、`3h 0min`、`3分30秒`、`180 分钟`、
  /// `1 小时 30 分钟`），同一屏里混用看起来像几个人各写各的。
  /// 现在统一成两种：
  /// - [formatDuration]：完整写法「1 小时 30 分钟」
  /// - 本方法：紧凑写法「1小时30分」，不足 1 分钟统一说「不足 1 分钟」
  ///
  /// 示例:
  /// - 0 / 30000 → "不足 1 分钟"
  /// - 1560000 → "26分钟"
  /// - 12360000 → "3小时26分"
  /// - 10800000 → "3小时"
  String formatDurationShort() {
    final minutes = this ~/ DurationConstants.millisecondsPerMinute;
    if (minutes < 1) return '不足 1 分钟';
    if (minutes < 60) return '$minutes分钟';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours小时' : '$hours小时$rest分';
  }
}
