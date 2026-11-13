import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/constants/app_constants.dart';

/// 版本号一致性。
///
/// 之前关于页把版本写死在代码里（v1.0.0），安装包其实已经是 1.1.8，
/// 评委对着 APK 文件名和关于页一眼就能看出对不上。版本号现在收敛到
/// AppInfo.version，这个测试保证它和 pubspec 里的 version 不会再次分叉。
void main() {
  test('AppInfo.version 与 pubspec.yaml 的 version 一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true)
        .firstMatch(pubspec);

    expect(match, isNotNull, reason: 'pubspec.yaml 里找不到 version 字段');
    expect(AppInfo.version, match!.group(1));
  });

  test('关于页展示串带 v 前缀与标语', () {
    expect(AppInfo.displayVersion, startsWith('v${AppInfo.version}'));
    expect(AppInfo.displayVersion, contains(AppInfo.tagline));
  });
}
