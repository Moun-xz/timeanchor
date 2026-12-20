import 'dart:convert';

import 'package:drift/drift.dart';
import '../database/app_database.dart';

class BackupIssue implements Exception {
  final String message;
  const BackupIssue(this.message);
  @override
  String toString() => message;
}

/// Only these application tables are portable. Neither preferences, authentication
/// tokens, API keys nor the local rollback copy are included in an upload.
extension HistoryBackup on AppDatabase {
  List<TableInfo> get _portable => [
        goals,
        userLabels,
        appUsageRecords,
        recordLabelMappings,
        pinnedLabels,
        goalTemplates,
        dailyStats,
      ];

  Future<void> _metadata() => customStatement(
      'CREATE TABLE IF NOT EXISTS local_profile (id INTEGER PRIMARY KEY CHECK(id=1), '
      'cutoff INTEGER NOT NULL, previous BLOB)');
  Future<int> historyCutoff() async {
    await _metadata();
    return (await customSelect('SELECT cutoff FROM local_profile WHERE id=1')
                .getSingleOrNull())
            ?.read<int>('cutoff') ??
        0;
  }

  Future<void> startInterval() async {
    await _metadata();
    await customStatement(
        'INSERT INTO local_profile(id,cutoff) VALUES(1,?) '
        'ON CONFLICT(id) DO UPDATE SET cutoff=excluded.cutoff',
        [DateTime.now().millisecondsSinceEpoch]);
  }

  Future<bool> hasUndo() async {
    await _metadata();
    return (await customSelect(
                'SELECT id FROM local_profile WHERE previous IS NOT NULL')
            .get())
        .isNotEmpty;
  }

  Future<void> forgetUndo() async {
    await _metadata();
    await customStatement('UPDATE local_profile SET previous=NULL');
  }

  Future<void> undoRestore() => transaction(() async {
        await _metadata();
        final row =
            await customSelect('SELECT previous FROM local_profile WHERE id=1')
                .getSingleOrNull();
        final previous = row?.readNullable<Uint8List>('previous');
        if (previous == null) throw const BackupIssue('没有可撤销的恢复');
        await restoreHistory(previous, preserve: false);
        await forgetUndo();
      });
  Future<void> requireIdle() async {
    if (await getActiveGoal() != null)
      throw const BackupIssue('请先结束正在进行的目标，再操作账号或备份');
  }

  Future<Uint8List> snapshotHistory() => transaction(() async {
        await requireIdle();
        final map = <String, dynamic>{'format': 1, 'schema': schemaVersion};
        for (final table in _portable) {
          final cols = table.$columns.map((c) => c.$name).toList();
          final rows = await customSelect(
                  'SELECT ${cols.join(",")} FROM ${table.actualTableName}')
              .get();
          map[table.actualTableName] = [
            for (final row in rows) [for (final c in cols) row.data[c]]
          ];
        }
        final bytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));
        if (bytes.length > 48 * 1024 * 1024)
          throw const BackupIssue('记录超过当前备份上限，请先导出本机数据');
        return bytes;
      });

  Future<void> restoreHistory(Uint8List bytes, {bool preserve = true}) async {
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map ||
        data['format'] != 1 ||
        data['schema'] != schemaVersion ||
        data['user_labels'] is! List ||
        (data['user_labels'] as List).isEmpty) {
      throw const BackupIssue('备份格式与当前版本不兼容，未改动本机数据');
    }
    // The receiving app determines every SQL identifier. Only bound primitive
    // values from an authenticated snapshot enter the transaction.
    await transaction(() async {
      await requireIdle();
      final before = preserve ? await snapshotHistory() : null;
      await startInterval();
      if (before != null)
        await customStatement(
            'UPDATE local_profile SET previous=? WHERE id=1', [before]);
      for (final table in _portable.reversed) {
        await delete(table).go();
      }
      for (final table in _portable) {
        final cols = table.$columns.map((c) => c.$name).toList();
        final name = table.actualTableName;
        final rows = data[name] as List;
        final sql =
            'INSERT INTO $name (${cols.join(",")}) VALUES (${List.filled(cols.length, "?").join(",")})';
        for (int offset = 0; offset < rows.length; offset += 500) {
          await batch((b) {
            for (final row in rows.skip(offset).take(500)) {
              if (row is! List ||
                  row.length != cols.length ||
                  row.any((e) => e != null && e is! int && e is! String)) {
                throw const BackupIssue('备份记录不完整，已取消恢复');
              }
              b.customStatement(sql, row.cast<Object?>());
            }
          });
        }
      }
      if (await getActiveGoal() != null ||
          (await customSelect('PRAGMA foreign_key_check').get()).isNotEmpty ||
          (await customSelect(
                      'SELECT id FROM app_usage_records WHERE duration<0 OR end_time<start_time LIMIT 1')
                  .get())
              .isNotEmpty) {
        throw const BackupIssue('备份中的关联或时间异常，已保留原有数据');
      }
    });
  }
}
