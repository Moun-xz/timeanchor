import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/services/usage_stats_service.dart';

void main() {
  final dayStart = DateTime(2026, 10, 21);
  final dayEnd = DateTime(2026, 10, 22);

  Map<String, dynamic> session({
    required String pkg,
    required DateTime start,
    required DateTime end,
    String? appName,
  }) =>
      {
        'packageName': pkg,
        'appName': appName ?? pkg,
        'startTime': start.millisecondsSinceEpoch,
        'endTime': end.millisecondsSinceEpoch,
        // 故意给一个错误的 duration，验证聚合时按起止时间重算。
        'duration': 999999999,
      };

  test('同一天的多段会话按 App 累加，时长按真实起止时间重算', () {
    final totals = UsageStatsService.aggregateSessions(
      [
        session(
          pkg: 'com.example.study',
          appName: '学习',
          start: DateTime(2026, 10, 21, 9),
          end: DateTime(2026, 10, 21, 10, 30),
        ),
        session(
          pkg: 'com.example.study',
          appName: '学习',
          start: DateTime(2026, 10, 21, 14),
          end: DateTime(2026, 10, 21, 14, 20),
        ),
      ],
      dayStart: dayStart,
      dayEnd: dayEnd,
    );

    expect(totals, hasLength(1));
    expect(totals.single.durationMs, 110 * 60 * 1000);
  });

  test('跨天会话只计算落在当天范围内的部分', () {
    final totals = UsageStatsService.aggregateSessions(
      [
        session(
          pkg: 'com.example.video',
          start: DateTime(2026, 10, 20, 23, 40),
          end: DateTime(2026, 10, 21, 0, 25),
        ),
      ],
      dayStart: dayStart,
      dayEnd: dayEnd,
    );

    expect(totals.single.durationMs, 25 * 60 * 1000);
  });

  test('昨天的会话不会混进今天，噪声包和重复会话会被过滤', () {
    final totals = UsageStatsService.aggregateSessions(
      [
        session(
          pkg: 'com.example.today',
          start: DateTime(2026, 10, 21, 8),
          end: DateTime(2026, 10, 21, 9),
        ),
        session(
          pkg: 'com.example.yesterday',
          start: DateTime(2026, 10, 20, 8),
          end: DateTime(2026, 10, 20, 9),
        ),
        session(
          pkg: 'com.android.systemui',
          start: DateTime(2026, 10, 21, 8),
          end: DateTime(2026, 10, 21, 10),
        ),
        session(
          pkg: 'com.example.today',
          start: DateTime(2026, 10, 21, 8),
          end: DateTime(2026, 10, 21, 9),
        ),
      ],
      dayStart: dayStart,
      dayEnd: dayEnd,
    );

    expect(totals, hasLength(1));
    expect(totals.single.packageName, 'com.example.today');
    expect(totals.single.durationMs, 60 * 60 * 1000);
  });

  test('无效时间范围不会产生记录', () {
    final totals = UsageStatsService.aggregateSessions(
      [
        session(
          pkg: 'com.example.bad',
          start: DateTime(2026, 10, 21, 10),
          end: DateTime(2026, 10, 21, 10),
        ),
      ],
      dayStart: dayStart,
      dayEnd: dayEnd,
    );
    expect(totals, isEmpty);
  });

  test('落库保留真实起止时间，跨天记录裁到 23:59:59.999', () {
    final service = UsageStatsService();
    final records = service.convertSessionsToRecords(
      [
        {
          'packageName': 'com.example.night',
          'appName': '夜间应用',
          'startTime': DateTime(2026, 10, 21, 23, 50).millisecondsSinceEpoch,
          'endTime': DateTime(2026, 10, 22, 0, 10).millisecondsSinceEpoch,
          'duration': 20 * 60 * 1000,
        },
      ],
      dayStart,
    );

    expect(records, hasLength(1));
    final record = records.single;
    expect(record.startTime.value,
        DateTime(2026, 10, 21, 23, 50).millisecondsSinceEpoch);
    expect(record.endTime.value,
        DateTime(2026, 10, 21, 23, 59, 59, 999).millisecondsSinceEpoch);
    expect(
        record.duration.value, record.endTime.value - record.startTime.value);
    expect(record.date.value, dayStart);
  });
}
