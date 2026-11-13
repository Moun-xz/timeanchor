import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/services/usage_stats_service.dart';

void main() {
  final service = UsageStatsService();
  final date = DateTime(2026, 10, 21);
  final dayStart = date.millisecondsSinceEpoch;

  test('2 秒的真实会话不会被 15 秒阈值丢弃', () {
    final records = service.convertSessionsToRecords([
      {
        'packageName': 'com.example.reader',
        'appName': '阅读',
        'startTime': dayStart + 1000,
        'endTime': dayStart + 3000,
      },
    ], date);

    expect(records, hasLength(1));
    expect(records.single.duration.value, 2000);
  });

  test('系统弹层、输入法和桌面不进入应用时间轴', () {
    final records = service.convertSessionsToRecords([
      for (final pkg in [
        'com.android.systemui',
        'com.android.inputmethod.latin',
        'com.miui.home',
        'com.example.study',
      ])
        {
          'packageName': pkg,
          'appName': pkg,
          'startTime': dayStart + 1000,
          'endTime': dayStart + 10000,
        },
    ], date);

    expect(records, hasLength(1));
    expect(
      records.single.packageName.value,
      'com.example.study',
    );
  });

  test('跨午夜的会话会被裁剪到所选日期内', () {
    final records = service.convertSessionsToRecords([
      {
        'packageName': 'com.example.study',
        'appName': '学习',
        'startTime': dayStart - 10 * 60 * 1000,
        'endTime': dayStart + 5 * 60 * 1000,
      },
    ], date);

    expect(records, hasLength(1));
    expect(records.single.startTime.value, dayStart);
    expect(records.single.duration.value, 5 * 60 * 1000);
  });
}
