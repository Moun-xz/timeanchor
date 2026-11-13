import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';

/// 月历上「哪天有记录」的小圆点依赖 datesWithRecords()。
///
/// 这条查询在 UI 里是被 try/catch 包着的（查不到就当没数据），所以 SQL 写错
/// 不会报错、只会让圆点永远不出现——安静地变成一个死功能。这里用内存库
/// 直接校验查询本身。
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertRecord({
    required String pkg,
    required DateTime day,
    int startHour = 9,
    int minutes = 30,
  }) async {
    final start =
        DateTime(day.year, day.month, day.day, startHour).millisecondsSinceEpoch;
    await db.into(db.appUsageRecords).insert(
          AppUsageRecordsCompanion.insert(
            packageName: pkg,
            appName: pkg,
            startTime: start,
            endTime: start + minutes * 60 * 1000,
            duration: minutes * 60 * 1000,
            date: DateTime(day.year, day.month, day.day),
            launchCount: const Value(1),
          ),
        );
  }

  test('只返回查询区间内、有记录的日期', () async {
    await insertRecord(pkg: 'a', day: DateTime(2026, 11, 1));
    await insertRecord(pkg: 'b', day: DateTime(2026, 11, 15));
    await insertRecord(pkg: 'c', day: DateTime(2026, 11, 30));
    // 区间外：10 月与 12 月
    await insertRecord(pkg: 'd', day: DateTime(2026, 10, 31));
    await insertRecord(pkg: 'e', day: DateTime(2026, 12, 1));

    final days = await db.datesWithRecords(
      from: DateTime(2026, 11, 1),
      to: DateTime(2026, 12, 1),
    );

    expect(days, {
      DateTime(2026, 11, 1),
      DateTime(2026, 11, 15),
      DateTime(2026, 11, 30),
    });
  });

  test('同一天多条记录只算一天', () async {
    for (var i = 0; i < 5; i++) {
      await insertRecord(pkg: 'pkg$i', day: DateTime(2026, 11, 8), startHour: 8 + i);
    }

    final days = await db.datesWithRecords(
      from: DateTime(2026, 11, 1),
      to: DateTime(2026, 12, 1),
    );

    expect(days.length, 1);
    expect(days.single, DateTime(2026, 11, 8));
  });

  test('没有记录的月份返回空集（不抛异常）', () async {
    await insertRecord(pkg: 'a', day: DateTime(2026, 11, 1));

    final days = await db.datesWithRecords(
      from: DateTime(2025, 3, 1),
      to: DateTime(2025, 4, 1),
    );

    expect(days, isEmpty);
  });
}
