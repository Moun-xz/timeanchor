import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 主题模式 Provider
class ThemeModeNotifier extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';
  static const _v2Key = 'ui_v2_dark_default';

  @override
  ThemeMode build() {
    _load();
    return ThemeMode.dark; // 深蓝科技风是默认视觉
  }

  void _load() async {
    final prefs = await SharedPreferences.getInstance();
    // 新版深蓝视觉第一次启动时强制切到深色；之后仍尊重用户在设置里的选择。
    if (prefs.getBool(_v2Key) != true) {
      state = ThemeMode.dark;
      await prefs.setString(_key, 'dark');
      await prefs.setBool(_v2Key, true);
      return;
    }
    final val = prefs.getString(_key);
    if (val == 'light') {
      state = ThemeMode.light;
    } else if (val == 'system') {
      state = ThemeMode.system;
    } else {
      state = ThemeMode.dark;
    }
  }

  void setMode(ThemeMode mode) async {
    state = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, mode.name);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);
