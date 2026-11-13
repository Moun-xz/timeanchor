import 'package:flutter/services.dart';
import '../utils/app_logger.dart';

/// 无障碍服务封装
/// 用于目标监控期间的精确 App 使用时间记录
class AccessibilityService {
  static const MethodChannel _channel =
      MethodChannel('com.looksee.app/accessibility');

  /// 检查无障碍服务是否已启用
  static Future<bool> isEnabled() async {
    try {
      final bool result =
          await _channel.invokeMethod('checkAccessibilityPermission');
      return result;
    } catch (e) {
      AppLogger.error('Error checking accessibility permission', e, null,
          'AccessibilityService');
      return false;
    }
  }

  /// 曾经成功开启过无障碍服务。
  ///
  /// 用来区分「第一次还没授权」和「授权过但被系统/MIUI 清掉了」：
  /// 后者要在页面上明确提示重新开启，而不是安静地当作未授权。
  static Future<bool> wasEnabled() async {
    try {
      final bool result =
          await _channel.invokeMethod('wasAccessibilityEnabled');
      return result;
    } catch (e) {
      AppLogger.error('Error reading accessibility history', e, null,
          'AccessibilityService');
      return false;
    }
  }

  /// 打开系统无障碍设置页面
  static Future<void> openSettings() async {
    try {
      await _channel.invokeMethod('openAccessibilitySettings');
    } catch (e) {
      AppLogger.error('Error opening accessibility settings', e, null,
          'AccessibilityService');
    }
  }

  /// 当前是否已允许忽略电池优化。
  static Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      final bool result =
          await _channel.invokeMethod('isIgnoringBatteryOptimizations');
      return result;
    } catch (e) {
      AppLogger.error('Error reading battery optimization state', e, null,
          'AccessibilityService');
      return false;
    }
  }

  /// 请求忽略电池优化，降低后台服务被系统清理的概率。
  static Future<void> requestIgnoreBatteryOptimizations() async {
    try {
      await _channel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (e) {
      AppLogger.error('Error requesting battery optimization exemption', e,
          null, 'AccessibilityService');
    }
  }

  /// 设置活跃的目标 ID
  /// 当目标开始时调用，设置为 goalId；目标结束时设置为 null
  ///
  /// [goalTitle] / [plannedMinutes] / [startedTs] 是给前台服务常驻通知用的：
  /// 通知上会显示「专注中：目标名 · 剩余 N 分钟」的倒计时。
  /// plannedMinutes 为 0（自由计时）时通知显示「已进行 N 分钟」。
  static Future<void> setActiveGoal(
    int? goalId, {
    String? goalTitle,
    int? plannedMinutes,
    int? startedTs,
  }) async {
    try {
      await _channel.invokeMethod('setActiveGoal', {
        'goalId': goalId,
        'goalTitle': goalTitle,
        'plannedMinutes': plannedMinutes,
        'startedTs': startedTs,
      });
    } catch (e) {
      AppLogger.error(
          'Error setting active goal', e, null, 'AccessibilityService');
    }
  }
}
