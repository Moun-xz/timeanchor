import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'tables.dart';
import '../utils/app_logger.dart';
import '../utils/day_range.dart';
import '../utils/label_semantics.dart';

part 'app_database.g.dart';

@DriftDatabase(tables: [
  AppUsageRecords,
  UserLabels,
  RecordLabelMappings,
  DailyStats,
  Goals,
  PinnedLabels,
  GoalTemplates
])
class AppDatabase extends _$AppDatabase {
  AppDatabase({String profileId = ''}) : super(_openConnection(profileId));

  /// 测试专用：传入内存数据库，避免测试碰真实用户数据。
  AppDatabase.forTesting(QueryExecutor executor) : super(executor);

  @override
  int get schemaVersion => 8;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          // 插入预设标签
          await _insertPresetLabels();
        },
        onUpgrade: (m, oldVersion, newVersion) async {
          // 历史版本的库不在任何发布包里：v1.0.0 交接基线就是 schemaVersion 8。
          // 原实现是一串并列的 `if (oldVersion == N)`——drift 一次升级只调一次
          // onUpgrade，从 v6 直接升到 v8 只会执行 "==6" 那一支，缺的表和列
          // 永远不会补上（createAll 的 IF NOT EXISTS 会把它掩盖掉，直到查询
          // 崩在 "no such column"）。改为「缺什么补什么」的幂等修复，
          // 从任意旧版本上来都能收敛到当前 schema。
          if (oldVersion < 8) {
            await _repairSchemaToCurrent(m);
          }
          // 下一版（9）在这里追加，保持 `oldVersion < N` 的级联写法：
          // if (oldVersion < 9) { await m.addColumn(...); }
        },
        beforeOpen: (details) async {
          // 这个库文件同时被原生侧（Kotlin AppUsageDatabase）读写。
          // 默认 journal 模式下两边同时写会立刻 SQLITE_BUSY，而原生侧
          // insert 失败只打一条日志——目标记录就这么静默丢了。
          // WAL 让读写不互斥，busy_timeout 给写事务留出等待窗口。
          await customStatement('PRAGMA journal_mode = WAL');
          await customStatement('PRAGMA busy_timeout = 5000');
          // 刻意不开 foreign_keys：原生侧写入的 goalId 取自 SharedPreferences，
          // 目标被清除后仍可能有在途写入，开约束会让这类记录整段写不进去
          // （原生 insert 失败只返回 -1）。孤儿记录交给 orphan_goal 那套逻辑兜。
          await _ensureIndexes();
        },
      );

  /// 把旧库补齐到当前 schema：缺表建表、缺列加列，全部幂等。
  Future<void> _repairSchemaToCurrent(Migrator m) async {
    for (final table in allTables) {
      final existing = await customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
        variables: [Variable.withString(table.actualTableName)],
      ).getSingleOrNull();
      if (existing == null) {
        await m.createTable(table);
        continue;
      }
      final columns =
          await customSelect('PRAGMA table_info(${table.actualTableName})')
              .get();
      final names = columns.map((row) => row.read<String>('name')).toSet();
      for (final column in table.$columns) {
        if (!names.contains(column.name)) {
          await m.addColumn(table, column);
        }
      }
    }
  }

  /// 建索引。表结构与 schemaVersion 无关，因此放在 beforeOpen 里用
  /// IF NOT EXISTS 幂等创建——加索引不需要升版本号，也不会被漏掉。
  /// 之前全库零索引：按 date / goal_id 的查询（时间轴、目标报告）全是全表扫。
  Future<void> _ensureIndexes() async {
    const statements = [
      'CREATE INDEX IF NOT EXISTS idx_usage_date ON app_usage_records (date)',
      'CREATE INDEX IF NOT EXISTS idx_usage_start ON app_usage_records (start_time)',
      'CREATE INDEX IF NOT EXISTS idx_usage_goal ON app_usage_records (goal_id)',
      'CREATE INDEX IF NOT EXISTS idx_mapping_record ON record_label_mappings (record_id)',
      'CREATE INDEX IF NOT EXISTS idx_mapping_label ON record_label_mappings (label_id)',
      'CREATE INDEX IF NOT EXISTS idx_goals_status ON goals (status)',
    ];
    for (final sql in statements) {
      await customStatement(sql);
    }
  }

  static QueryExecutor _openConnection(String id) {
    if (id.isNotEmpty && !RegExp(r'^[a-f0-9]{64}$').hasMatch(id))
      throw ArgumentError('profile');
    return driftDatabase(name: id.isEmpty ? 'looksee_db' : 'looksee_db_$id');
  }

  // ===== 预设标签 =====
  Future<void> _insertPresetLabels() async {
    final presets = [
      UserLabelsCompanion.insert(
        name: '学习',
        emoji: '📚',
        color: 0xFF4A90D9,
        isPreset: const Value(true),
        isEffective: const Value(true),
        sortOrder: const Value(0),
      ),
      UserLabelsCompanion.insert(
        name: '工作',
        emoji: '💻',
        color: 0xFF7C4DFF,
        isPreset: const Value(true),
        isEffective: const Value(true),
        sortOrder: const Value(1),
      ),
      UserLabelsCompanion.insert(
        name: '网课',
        emoji: '🎓',
        color: 0xFF00ACC1,
        isPreset: const Value(true),
        isEffective: const Value(true),
        sortOrder: const Value(2),
      ),
      UserLabelsCompanion.insert(
        name: '运动',
        emoji: '🏃',
        color: 0xFF43A047,
        isPreset: const Value(true),
        isEffective: const Value(true),
        sortOrder: const Value(3),
      ),
      UserLabelsCompanion.insert(
        name: '休息',
        emoji: '😴',
        color: 0xFF78909C,
        isPreset: const Value(true),
        isEffective: const Value(false),
        sortOrder: const Value(4),
      ),
      UserLabelsCompanion.insert(
        name: '娱乐',
        emoji: '🎮',
        color: 0xFFFF7043,
        isPreset: const Value(true),
        isEffective: const Value(false),
        sortOrder: const Value(5),
      ),
      UserLabelsCompanion.insert(
        name: '社交',
        emoji: '💬',
        color: 0xFFEC407A,
        isPreset: const Value(true),
        isEffective: const Value(false),
        sortOrder: const Value(6),
      ),
      UserLabelsCompanion.insert(
        name: '购物',
        emoji: '🛒',
        color: 0xFFFFB300,
        isPreset: const Value(true),
        isEffective: const Value(false),
        sortOrder: const Value(7),
      ),
      UserLabelsCompanion.insert(
        name: '刷视频',
        emoji: '📺',
        color: 0xFFFF5252,
        isPreset: const Value(true),
        isEffective: const Value(false),
        sortOrder: const Value(8),
      ),
      UserLabelsCompanion.insert(
        name: '其他',
        emoji: '✨',
        color: 0xFF9E9E9E,
        isPreset: const Value(true),
        isEffective: const Value(false),
        sortOrder: const Value(9),
      ),
    ];
    await batch((b) => b.insertAll(userLabels, presets));
  }

  // ===== 使用记录 CRUD =====

  /// 获取所有记录（用于数据导出）
  Future<List<AppUsageRecord>> getAllRecords() {
    return (select(appUsageRecords)
          ..orderBy([(t) => OrderingTerm.desc(t.startTime)]))
        .get();
  }

  /// 导出用：一次性取回「记录 -> 标签」的映射
  ///
  /// 每条记录可能有 0 个或多个标签，这里按 recordId 聚合。
  /// 刻意不用 join 把标签拼进记录查询里 —— join 会让同一条记录重复出现，
  /// 使用时长会被重复累计，导出的统计口径就错了。
  Future<Map<int, List<RecordLabelInfo>>> getRecordLabelsMap() async {
    final rows = await (select(recordLabelMappings).join([
      innerJoin(
          userLabels, userLabels.id.equalsExp(recordLabelMappings.labelId)),
    ])).get();

    final map = <int, List<RecordLabelInfo>>{};
    for (final row in rows) {
      final mapping = row.readTable(recordLabelMappings);
      final label = row.readTable(userLabels);
      map.putIfAbsent(mapping.recordId, () => <RecordLabelInfo>[]).add(
          RecordLabelInfo(name: label.name, isEffective: label.isEffective));
    }
    return map;
  }

  Future<List<AppUsageRecord>> getRecordsByDate(DateTime date) {
    final start = startOfDay(date);
    final end = startOfNextDay(date);
    return (select(appUsageRecords)
          ..where(
            (t) =>
                t.date.isBiggerOrEqualValue(start) &
                t.date.isSmallerThanValue(end),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.startTime)]))
        .get();
  }

  /// 只返回 UsageStats 来源的记录（goalId == null）
  /// 用于时间轴展示和增量同步逻辑，避免与目标监控记录混淆
  Future<List<AppUsageRecord>> getUsageStatsRecordsByDate(DateTime date) {
    final start = startOfDay(date);
    final end = startOfNextDay(date);
    return (select(appUsageRecords)
          ..where(
            (t) =>
                t.date.isBiggerOrEqualValue(start) &
                t.date.isSmallerThanValue(end) &
                t.goalId.isNull(),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.startTime)]))
        .get();
  }

  Future<void> clearRecordsForDate(DateTime date) async {
    final start = startOfDay(date);
    final end = startOfNextDay(date);
    await (delete(appUsageRecords)
          ..where(
            (t) =>
                t.date.isBiggerOrEqualValue(start) &
                t.date.isSmallerThanValue(end),
          ))
        .go();
    AppLogger.debug('Cleared records for ${date.toIso8601String()}', 'DB');
  }

  /// 只清空指定日期的 UsageStats 来源记录（goalId == null）。
  ///
  /// 与 [clearRecordsForDate] 的区别：后者会把目标监控记录（goalId != null）
  /// 一起删掉。全量重建当天 UsageStats 数据时必须用这个，否则会把目标期间的
  /// 秒级监控记录一并清掉。
  Future<void> clearUsageStatsRecordsForDate(DateTime date,
      {int since = 0}) async {
    final start = startOfDay(date);
    final end = startOfNextDay(date);
    // 外键级联在本库未启用，清除旧行前要一并移除映射。
    final ids = selectOnly(appUsageRecords)
      ..addColumns([appUsageRecords.id])
      ..where(appUsageRecords.date.isBiggerOrEqualValue(start) &
          appUsageRecords.date.isSmallerThanValue(end) &
          appUsageRecords.goalId.isNull() &
          appUsageRecords.startTime.isBiggerOrEqualValue(since));
    await (delete(recordLabelMappings)..where((r) => r.recordId.isInQuery(ids)))
        .go();
    final removed = await (delete(appUsageRecords)
          ..where(
            (t) =>
                t.date.isBiggerOrEqualValue(start) &
                t.date.isSmallerThanValue(end) &
                t.goalId.isNull() &
                t.startTime.isBiggerOrEqualValue(since),
          ))
        .go();
    AppLogger.debug(
      'Cleared $removed usage-stats records for ${date.toIso8601String()}',
      'DB',
    );
  }

  Future<int> insertRecord(AppUsageRecordsCompanion record) =>
      into(appUsageRecords).insert(record);

  /// 批量插入 UsageStats 来源记录。
  ///
  /// 去重只在本批次内做，**不再拿「今天」的记录当参照**。
  /// 原来的实现无论补哪一天，都去查 `DateTime.now()` 当天的记录做去重；
  /// 补历史日期时这个参照集完全错误，而且会把同一批里合法的重复片段误判。
  /// 调用方（时间轴 `_rebuildDay`）本来就会先清空目标日期，再整体重写，
  /// 所以这里只需要防止同一批数据内部的完全重复。
  Future<void> insertRecords(List<AppUsageRecordsCompanion> records) async {
    if (records.isEmpty) return;

    final seen = <String>{};
    final uniqueRecords = <AppUsageRecordsCompanion>[];
    for (final r in records) {
      final key =
          '${r.packageName.value}::${r.startTime.value}::${r.endTime.value}';
      if (seen.add(key)) {
        uniqueRecords.add(r);
      } else {
        AppLogger.debug('Skipping duplicate record in batch: $key', 'DB');
      }
    }

    if (uniqueRecords.isNotEmpty) {
      await batch((b) => b.insertAll(appUsageRecords, uniqueRecords));
    }
    AppLogger.debug(
      'Inserted ${uniqueRecords.length}/${records.length} records '
          '(${records.length - uniqueRecords.length} in-batch duplicates skipped)',
      'DB',
    );
  }

  // ===== 标签 CRUD =====
  Future<List<UserLabel>> getAllLabels() =>
      (select(userLabels)..orderBy([(t) => OrderingTerm.asc(t.sortOrder)]))
          .get();

  Stream<List<UserLabel>> watchAllLabels() =>
      (select(userLabels)..orderBy([(t) => OrderingTerm.asc(t.sortOrder)]))
          .watch();

  Future<int> insertLabel(UserLabelsCompanion label) =>
      into(userLabels).insert(label);

  Future<bool> updateLabel(UserLabel label) =>
      update(userLabels).replace(label);

  Future<int> deleteLabel(int id) => transaction(() async {
        final affected = await (selectOnly(appUsageRecords, distinct: true)
              ..addColumns([appUsageRecords.date])
              ..join([
                innerJoin(recordLabelMappings,
                    recordLabelMappings.recordId.equalsExp(appUsageRecords.id))
              ])
              ..where(recordLabelMappings.labelId.equals(id) &
                  appUsageRecords.goalId.isNull()))
            .get();
        await (delete(pinnedLabels)..where((r) => r.labelId.equals(id))).go();
        await (delete(recordLabelMappings)..where((r) => r.labelId.equals(id)))
            .go();
        final count =
            await (delete(userLabels)..where((t) => t.id.equals(id))).go();
        for (final row in affected) {
          await refreshDailyStat(row.read(appUsageRecords.date)!);
        }
        return count;
      });

  // ===== 标签关联 =====
  Future<int> tagRecord({
    required int recordId,
    required int labelId,
    String? note,
  }) async {
    // ✅ 先删除该记录的所有旧标签（一个记录只能有一个标签）
    await (delete(recordLabelMappings)
          ..where((t) => t.recordId.equals(recordId)))
        .go();

    // ✅ 然后插入新标签
    return into(recordLabelMappings).insert(
      RecordLabelMappingsCompanion.insert(
        recordId: recordId,
        labelId: labelId,
        note: Value(note),
        taggedAt: DateTime.now(),
      ),
    );
  }

  /// 一次给多条记录打同一个标签。
  ///
  /// 复盘页展示时会先把同一 App 的相邻碎片合并成一段，用户点的「一段」其实
  /// 覆盖了多条原始记录。如果只给合并后的第一条打标签，统计（按原始记录累加
  /// 标签时长）就只会算到那一小段，和界面上显示的整段时长对不上。
  /// 所以打标签必须覆盖这条合并段落的全部原始记录。
  Future<void> tagRecords({
    required List<int> recordIds,
    required int labelId,
    String? note,
  }) async {
    if (recordIds.isEmpty) return;
    final now = DateTime.now();
    // 先清掉这些记录的旧标签（一条记录只保留一个标签）
    await (delete(recordLabelMappings)
          ..where((t) => t.recordId.isIn(recordIds)))
        .go();
    await batch((b) {
      b.insertAll(
        recordLabelMappings,
        recordIds.map((id) => RecordLabelMappingsCompanion.insert(
              recordId: id,
              labelId: labelId,
              note: Value(note),
              taggedAt: now,
            )),
      );
    });
  }

  /// 时间轴同步会重建行 ID。用与同步相同的包名 + 开始时间定位片段，
  /// 防止在弹窗停留期间发生同步后写到已删除的行。
  Future<List<int>> timelineRecordIds(
      AppUsageRecord first, List<int> starts) async {
    final rows = await (select(appUsageRecords)
          ..where((r) =>
              r.goalId.isNull() &
              r.packageName.equals(first.packageName) &
              r.startTime.isIn(starts)))
        .get();
    if (rows.length != starts.length ||
        rows.map((r) => r.startTime).toSet().length != starts.length) {
      throw StateError('时间段已变化');
    }
    return rows.map((r) => r.id).toList();
  }

  /// 改标、清除、自动标注规则和日统计在同一事务内提交。
  /// 目标报告不使用时间轴自动标注规则。
  Future<void> setSegmentLabel({
    required AppUsageRecord first,
    required List<int> recordIds,
    required int? labelId,
    List<int>? timelineStarts,
    bool pin = false,
  }) =>
      transaction(() async {
        final isTimeline = timelineStarts != null;
        if (recordIds.isEmpty || isTimeline != (first.goalId == null)) {
          throw ArgumentError('记录来源不一致');
        }
        final ids = isTimeline
            ? await timelineRecordIds(first, timelineStarts)
            : recordIds;
        if (labelId == null) {
          await (delete(recordLabelMappings)
                ..where((t) => t.recordId.isIn(ids)))
              .go();
        } else {
          await tagRecords(recordIds: ids, labelId: labelId);
        }
        if (isTimeline) {
          if (pin && labelId != null) {
            await pinLabel(first.packageName, labelId);
          } else {
            await unpinLabel(first.packageName);
          }
          await refreshDailyStat(first.date);
        }
      });

  Future<List<RecordLabelMapping>> getLabelsByRecord(int recordId) {
    return (select(recordLabelMappings)
          ..where((t) => t.recordId.equals(recordId)))
        .get();
  }

  /// 批量查询多个记录的标签映射（解决 N+1 查询问题）
  Future<List<RecordLabelMapping>> getAllLabelMappingsByRecordIds(
      List<int> recordIds) {
    if (recordIds.isEmpty) return Future.value([]);
    return (select(recordLabelMappings)
          ..where((t) => t.recordId.isIn(recordIds)))
        .get();
  }

  /// 批量查询指定日期内所有记录的标签映射(解决N+1查询问题)
  Future<List<RecordLabelMapping>> getAllLabelMappingsForDate(
      DateTime date) async {
    final start = startOfDay(date);
    final end = startOfNextDay(date);

    final rows = await (select(recordLabelMappings).join([
      innerJoin(appUsageRecords,
          appUsageRecords.id.equalsExp(recordLabelMappings.recordId)),
    ])
          ..where(
            appUsageRecords.startTime.isBiggerOrEqualValue(
                  start.millisecondsSinceEpoch,
                ) &
                appUsageRecords.startTime.isSmallerThanValue(
                  end.millisecondsSinceEpoch,
                ),
          ))
        .get();

    return rows.map((row) => row.readTable(recordLabelMappings)).toList();
  }

  // ===== 统计 =====
  // 获取当日统计数据（返回所有标签的时长分配）
  Future<Map<String, int>> getDurationByLabel(DateTime date) async {
    try {
      final start = startOfDay(date);
      final end = startOfNextDay(date);

      // ✅ 只统计 UsageStats 来源记录（goalId == null），避免目标监控记录重复计入时长
      final allRecords = await (select(appUsageRecords)
            ..where(
              (t) =>
                  t.date.isBiggerOrEqualValue(start) &
                  t.date.isSmallerThanValue(end) &
                  t.goalId.isNull(),
            ))
          .get();

      if (allRecords.isEmpty) {
        AppLogger.debug('No records for ${date.toIso8601String()}', 'DB');
        return {};
      }

      AppLogger.debug(
          'Found ${allRecords.length} records for ${date.toIso8601String()}',
          'DB');

      // 获取已打标签的记录
      final labeledMappings = await (select(recordLabelMappings).join([
        innerJoin(
            userLabels, userLabels.id.equalsExp(recordLabelMappings.labelId)),
      ])
            ..where(recordLabelMappings.recordId
                .isIn(allRecords.map((r) => r.id).toList())))
          .get();

      final result = <String, int>{};
      final labeledRecordIds = <int>{};

      AppLogger.debug('Found ${labeledMappings.length} label mappings', 'DB');

      // 统计已打标签的时长（只取每个记录的第一个标签）
      for (final row in labeledMappings) {
        final label = row.readTable(userLabels);
        final mapping = row.readTable(recordLabelMappings);

        // ✅ 跳过已计算过的记录（防止多标签重复计算）
        if (labeledRecordIds.contains(mapping.recordId)) {
          continue;
        }
        labeledRecordIds.add(mapping.recordId);

        final record = allRecords.firstWhere((r) => r.id == mapping.recordId);
        result[label.name] = (result[label.name] ?? 0) + record.duration;
      }

      // 统计未打标签的时长放入"其他"
      final unlabeledDuration = allRecords
          .where((r) => !labeledRecordIds.contains(r.id))
          .fold(0, (s, r) => s + r.duration);
      if (unlabeledDuration > 0) {
        result['其他'] = (result['其他'] ?? 0) + unlabeledDuration;
      }

      AppLogger.debug('getDurationByLabel result: $result', 'DB');
      return result;
    } catch (e, stackTrace) {
      AppLogger.error('Error in getDurationByLabel', e, stackTrace, 'DB');
      return {};
    }
  }

  /// 读取某一天的汇总（总时长 / 有效 / 休闲）。没有记录返回 null。
  Future<DailyStat?> getDailyStat(DateTime date) {
    final dayStart = DateTime(date.year, date.month, date.day);
    return (select(dailyStats)..where((t) => t.date.equals(dayStart)))
        .getSingleOrNull();
  }

  Future<List<DailyStat>> getDailyStatsRange(DateTime from, DateTime to) {
    final start = startOfDay(from);
    final end = startOfNextDay(to);
    return (select(dailyStats)
          ..where(
            (t) =>
                t.date.isBiggerOrEqualValue(start) &
                t.date.isSmallerThanValue(end),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.date)]))
        .get();
  }

  Future<void> upsertDailyStat(DailyStatsCompanion stat) async {
    // 先删除同一天的旧记录，再插入新记录
    // date 是必填列，同一天只保留最新一份统计
    await (delete(dailyStats)..where((t) => t.date.equals(stat.date.value)))
        .go();
    await into(dailyStats).insert(stat);
  }

  // 根据当日 AppUsageRecords 和 RecordLabelMappings 重新计算并写入 DailyStats
  Future<void> refreshDailyStat(DateTime date) async {
    final start = DateTime(date.year, date.month, date.day);

    // DailyStats 表示「全天手机使用」，只允许 UsageStats 轨道参与。
    // goalId != null 的无障碍记录与 UsageStats 在时间上重叠，混入会造成
    // 总时长翻倍，并进一步污染 AI 今日洞察与最近 7 天摘要。
    final records = await getUsageStatsRecordsByDate(start);

    if (records.isEmpty) {
      // 清除以前版本可能留下的错误汇总，避免 AI 继续读到旧值。
      await (delete(dailyStats)..where((t) => t.date.equals(start))).go();
      return;
    }

    final totalScreenTime = records.fold(0, (s, r) => s + r.duration);
    final totalLaunchCount =
        records.fold(0, (s, r) => s + r.launchCount); // ✅ 计算总启动次数
    final appCount = records.map((r) => r.packageName).toSet().length;

    // 已打标签的记录 ID
    final mappings = await (select(recordLabelMappings).join([
      innerJoin(
          userLabels, userLabels.id.equalsExp(recordLabelMappings.labelId)),
    ])
          ..where(recordLabelMappings.recordId
              .isIn(records.map((r) => r.id).toList())))
        .get();

    int effectiveTime = 0;
    int entertainTime = 0;
    final labeledRecordIds = <int>{};
    // ✅ 先按 id 建索引：原实现在映射循环里对 records 做线性查找，
    //    复杂度是 O(映射数 × 记录数)，数据一多就是卡顿主因
    final recordById = <int, AppUsageRecord>{for (final r in records) r.id: r};

    for (final row in mappings) {
      final label = row.readTable(userLabels);
      final mapping = row.readTable(recordLabelMappings);
      // ✅ 如果找不到对应记录（数据不一致），跳过而不是用 records.first 兜底
      final record = recordById[mapping.recordId];
      if (record == null) continue;
      labeledRecordIds.add(mapping.recordId);
      if (label.isEffective) {
        effectiveTime += record.duration;
      } else if (label.isLeisure) {
        entertainTime += record.duration;
      }
    }

    final unlabeledTime = records
        .where((r) => !labeledRecordIds.contains(r.id))
        .fold(0, (s, r) => s + r.duration);

    await upsertDailyStat(DailyStatsCompanion.insert(
      date: start,
      totalScreenTime: totalScreenTime,
      effectiveTime: effectiveTime,
      entertainTime: entertainTime,
      unlabeledTime: unlabeledTime,
      appCount: appCount,
      totalLaunchCount: Value(totalLaunchCount), // ✅ 保存总启动次数
      updatedAt: DateTime.now(),
    ));
  }

  Future<void> refreshAllDailyStats() async {
    AppLogger.info('Recalculating all daily stats...', 'DB');
    final allRecords = await select(appUsageRecords).get();
    if (allRecords.isEmpty) {
      AppLogger.debug('No records found', 'DB');
      return;
    }
    final recordsByDate = <DateTime, List<AppUsageRecord>>{};
    for (final record in allRecords) {
      final dateKey =
          DateTime(record.date.year, record.date.month, record.date.day);
      recordsByDate.putIfAbsent(dateKey, () => []).add(record);
    }
    for (final date in recordsByDate.keys) {
      await refreshDailyStat(date);
    }
    AppLogger.info('Refreshed ${recordsByDate.length} daily stats', 'DB');
  }

  /// 只重算最近 [days] 天的统计数据（启动维护用）。
  ///
  /// 与 [refreshAllDailyStats] 的区别：这里只 SELECT date 一列来确定需要重算的
  /// 日期，不把整张 app_usage_records 读进内存。记录攒多了以后，
  /// 全量版本会随数据量线性变慢，而它以前是挂在冷启动路径上的。
  Future<void> refreshRecentDailyStats({int days = 7}) async {
    if (days <= 0) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final from = today.subtract(Duration(days: days - 1));

    final rows = await (selectOnly(appUsageRecords)
          ..addColumns([appUsageRecords.date])
          ..where(appUsageRecords.date.isBiggerOrEqualValue(from)))
        .get();

    final dates = <DateTime>{};
    for (final row in rows) {
      final d = row.read(appUsageRecords.date);
      if (d == null) continue;
      dates.add(DateTime(d.year, d.month, d.day));
    }

    for (final date in dates) {
      await refreshDailyStat(date);
    }
    AppLogger.info('Refreshed ${dates.length} recent daily stats', 'DB');
  }

  /// 返回 `[from, to)` 内**有使用记录**的那些日期（归一化到本地零点）。
  ///
  /// 给月历画「哪天有记录」的小圆点用。只 SELECT date 一列并让 SQLite
  /// group by 去重：一个月最多 31 行，比把整月明细读回来再在 Dart 侧做集合
  /// 便宜一个量级——月历是随手打开的弹窗，不该为了几个圆点扫全表。
  Future<Set<DateTime>> datesWithRecords({
    required DateTime from,
    required DateTime to,
  }) async {
    final rows = await (selectOnly(appUsageRecords)
          ..addColumns([appUsageRecords.date])
          ..where(appUsageRecords.date.isBiggerOrEqualValue(from) &
              appUsageRecords.date.isSmallerThanValue(to))
          ..groupBy([appUsageRecords.date]))
        .get();

    final days = <DateTime>{};
    for (final row in rows) {
      final d = row.read(appUsageRecords.date);
      if (d == null) continue;
      days.add(DateTime(d.year, d.month, d.day));
    }
    return days;
  }

  Future<void> cleanupDuplicateDailyStats() async {
    AppLogger.info('Cleaning up duplicate DailyStats...', 'DB');
    final allStats = await select(dailyStats).get();
    AppLogger.debug('Total DailyStats count: ${allStats.length}', 'DB');
    if (allStats.isEmpty) {
      AppLogger.debug('No DailyStats found, nothing to clean', 'DB');
      return;
    }
    final statsByDate = <DateTime, List<DailyStat>>{};
    for (final stat in allStats) {
      final dateKey = DateTime(stat.date.year, stat.date.month, stat.date.day);
      statsByDate.putIfAbsent(dateKey, () => []).add(stat);
    }
    AppLogger.debug('Found ${statsByDate.length} unique dates', 'DB');
    final duplicates =
        statsByDate.entries.where((e) => e.value.length > 1).toList();
    if (duplicates.isEmpty) {
      AppLogger.debug('No duplicates found', 'DB');
      return;
    }
    AppLogger.warning('Found ${duplicates.length} dates with duplicates', 'DB');
    int totalDeleted = 0;
    for (final entry in duplicates) {
      final date = entry.key;
      final stats = entry.value;
      stats.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final toDelete = stats.skip(1).map((s) => s.id).toList();
      if (toDelete.isEmpty) continue;
      AppLogger.debug(
          'Date $date: keeping newest, deleting ${toDelete.length}', 'DB');
      // ✅ 一天只发一条 DELETE，而不是逐条执行
      await (delete(dailyStats)..where((t) => t.id.isIn(toDelete))).go();
      totalDeleted += toDelete.length;
    }
    AppLogger.info('Deleted $totalDeleted duplicate records', 'DB');
  }

  /// 修复历史 UsageStats 记录的时间/日期/时长。
  ///
  /// 旧版本同步时出现过两类脏数据：
  /// 1. `date` 不是 startTime 所在自然日（补历史日期时曾用“今天”做参照）；
  /// 2. `duration` 与 `endTime - startTime` 不一致（曾经把系统累计值当增量写）。
  ///
  /// 时间轴按 `date` 查询、概览按时长求和，这两个字段一旦不一致，界面就会
  /// 出现「选中 10/20 却显示 10/21 的时长」。这里只修 UsageStats 来源
  /// （goalId == null）的最近记录，不动目标监控记录和用户标签。
  Future<int> repairUsageStatsRecords({int days = 30}) async {
    final from =
        DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
    final rows = await (select(appUsageRecords)
          ..where((t) =>
              t.goalId.isNull() & t.startTime.isBiggerOrEqualValue(from)))
        .get();

    var repaired = 0;
    var duplicates = 0;
    // 旧版本启动时「今天同步」和「7 天回填」是并发跑的，
    // 两个 _rebuildDay(today) 可能把同一段会话各插一遍（rowId 不同）。
    // 这里按包名 + 起止时间做一次精确去重，留最早那条。
    final seen = <String, int>{};
    final duplicateIds = <int>[];

    await batch((b) {
      for (final r in rows) {
        if (r.startTime <= 0 || r.endTime <= r.startTime) continue;

        final key = '${r.packageName}|${r.startTime}|${r.endTime}';
        if (seen.containsKey(key)) {
          duplicateIds.add(r.id);
          duplicates++;
          continue;
        }
        seen[key] = r.id;

        final start = DateTime.fromMillisecondsSinceEpoch(r.startTime);
        final day = DateTime(start.year, start.month, start.day);
        final duration = r.endTime - r.startTime;
        final dateChanged = r.date.year != day.year ||
            r.date.month != day.month ||
            r.date.day != day.day;
        if (!dateChanged && duration == r.duration) continue;

        b.update(
          appUsageRecords,
          AppUsageRecordsCompanion(
            date: Value(day),
            duration: Value(duration),
          ),
          where: (t) => t.id.equals(r.id),
        );
        repaired++;
      }

      for (final id in duplicateIds) {
        b.deleteWhere(appUsageRecords, (t) => t.id.equals(id));
      }
    });

    if (repaired > 0 || duplicates > 0) {
      AppLogger.info(
        'Repaired $repaired usage-stats records, removed $duplicates duplicates',
        'DB',
      );
      await refreshRecentDailyStats(days: days);
    }
    return repaired + duplicates;
  }

  Future<int> cleanupInvalidUsageRecords() async {
    AppLogger.info('Cleaning up invalid usage records...', 'DB');

    // ✅ 只查主键，不把整张表读进内存
    final invalidRows = await (selectOnly(appUsageRecords)
          ..addColumns([appUsageRecords.id])
          ..where(appUsageRecords.startTime
              .isBiggerOrEqual(appUsageRecords.endTime)))
        .get();

    final toDelete = <int>[];
    for (final row in invalidRows) {
      final id = row.read(appUsageRecords.id);
      if (id != null) toDelete.add(id);
    }

    if (toDelete.isEmpty) {
      AppLogger.debug('No invalid records found, nothing to clean', 'DB');
      return 0;
    }

    // ✅ 一条 DELETE 处理完，而不是逐条执行
    final deleted =
        await (delete(appUsageRecords)..where((t) => t.id.isIn(toDelete))).go();
    AppLogger.info('Deleted $deleted invalid records', 'DB');
    return deleted;
  }

  // ===== 目标 CRUD =====
  /// 获取所有目标
  Future<List<Goal>> getAllGoals() {
    return (select(goals)..orderBy([(t) => OrderingTerm.desc(t.startTime)]))
        .get();
  }

  /// 获取进行中的目标
  Future<Goal?> getActiveGoal() {
    return (select(goals)
          ..where((t) => t.status.equals('active'))
          ..limit(1))
        .getSingleOrNull();
  }

  /// 创建目标
  Future<int> createGoal({
    required String title,
    String? description,
    int? plannedDuration,
  }) async {
    final now = DateTime.now();
    final id = await into(goals).insert(
      GoalsCompanion.insert(
        title: title,
        description: Value(description),
        plannedDuration: plannedDuration ?? 0, // 0 表示自由计时（无固定时长）
        startTime: now.millisecondsSinceEpoch,
        status: 'active',
        createdAt: now,
      ),
    );
    AppLogger.info('Created goal #$id: $title (${plannedDuration}min)', 'DB');
    return id;
  }

  /// 结束目标
  Future<void> completeGoal(int goalId,
      {bool? completed, String? userNote}) async {
    final goal = await getGoalById(goalId);
    if (goal == null) return;

    final now = DateTime.now();
    final actualDurationMs = now.millisecondsSinceEpoch - goal.startTime;
    final actualDurationMin = (actualDurationMs / 60000).round();

    await (update(goals)..where((t) => t.id.equals(goalId))).write(
      GoalsCompanion(
        endTime: Value(now.millisecondsSinceEpoch),
        actualDuration: Value(actualDurationMin),
        status: const Value('completed'),
        completed: Value(completed),
        userNote: Value(userNote),
      ),
    );
    AppLogger.info(
        'Completed goal #$goalId: actual duration = ${actualDurationMin}min, completed=$completed',
        'DB');
  }

  /// 取消目标
  Future<void> cancelGoal(int goalId) async {
    final now = DateTime.now();
    final goal = await getGoalById(goalId);
    if (goal == null) return;

    final actualDurationMs = now.millisecondsSinceEpoch - goal.startTime;
    final actualDurationMin = (actualDurationMs / 60000).round();

    await (update(goals)..where((t) => t.id.equals(goalId))).write(
      GoalsCompanion(
        endTime: Value(now.millisecondsSinceEpoch),
        actualDuration: Value(actualDurationMin),
        status: const Value('cancelled'),
      ),
    );
    AppLogger.info(
        'Cancelled goal #$goalId: actual duration = ${actualDurationMin}min',
        'DB');
  }

  /// 根据 ID 获取目标
  Future<Goal?> getGoalById(int goalId) {
    return (select(goals)..where((t) => t.id.equals(goalId))).getSingleOrNull();
  }

  /// 自动结束超时的进行中目标（孤儿目标兜底）。
  ///
  /// 目标没有暂停语义，一切时长都是墙钟连续计算；用户忘了点「结束」
  /// （手机没电、进程被杀后一直没回来）时，目标会永远 active：
  /// 卡片计时封顶停走、报告的息屏/其他变成荒谬数字，无障碍服务还会
  /// 继续往这个目标写记录。开始时间超过 [maxAge] 的 active 目标在
  /// 启动维护时收尾为 cancelled——cancelled 不进任何完成口径
  /// （趋势/完成率），只在列表里如实展示，用户仍可查看报告。
  Future<int> autoEndStaleGoals({
    Duration maxAge = const Duration(hours: 24),
  }) async {
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final cutoff = now.subtract(maxAge).millisecondsSinceEpoch;
    final stale = await (select(goals)
          ..where((t) =>
              t.status.equals('active') &
              t.startTime.isSmallerThanValue(cutoff)))
        .get();
    if (stale.isEmpty) return 0;

    for (final g in stale) {
      await (update(goals)..where((t) => t.id.equals(g.id))).write(
        GoalsCompanion(
          endTime: Value(nowMs),
          actualDuration: Value(((nowMs - g.startTime) / 60000).round()),
          status: const Value('cancelled'),
          userNote: Value(g.userNote ?? '超过 24 小时未手动结束，已自动收尾'),
        ),
      );
      AppLogger.info(
          'Auto-ended stale goal #${g.id} (${g.title}), started ${g.startTime}',
          'DB');
    }
    return stale.length;
  }

  /// 获取同名目标历史（按 startTime 升序），仅返回已完成的
  Future<List<Goal>> getGoalsByTitle(String title) {
    return (select(goals)
          ..where((t) => t.title.equals(title) & t.status.equals('completed'))
          ..orderBy([(t) => OrderingTerm.asc(t.startTime)]))
        .get();
  }

  /// 保存 AI 复盘文本（生成完毕后调用，避免用户重复消耗 token）
  Future<void> saveAiReview(int goalId, String reviewText) async {
    await (update(goals)..where((t) => t.id.equals(goalId))).write(
      GoalsCompanion(aiReviewText: Value(reviewText)),
    );
    AppLogger.debug('AI review saved for goal $goalId', 'DB');
  }

  /// 保存 AI 复盘反馈：1=👍 有帮助  0=👎 没帮助；null=清除反馈。
  /// 传 null 用于「重新生成复盘」时清掉挂在旧文本上的旧反馈。
  Future<void> saveAiReviewFeedback(int goalId, int? feedback) async {
    await (update(goals)..where((t) => t.id.equals(goalId))).write(
      GoalsCompanion(aiReviewFeedback: Value(feedback)),
    );
    AppLogger.debug(
        'AI review feedback($feedback) saved for goal $goalId', 'DB');
  }

  /// 获取目标内的所有使用记录
  Future<List<AppUsageRecord>> getRecordsByGoal(int goalId) {
    return (select(appUsageRecords)
          ..where((t) => t.goalId.equals(goalId))
          ..orderBy([(t) => OrderingTerm.asc(t.startTime)]))
        .get();
  }

  /// 计算目标内的有效/分心时长
  /// total 使用目标的实际时长（endTime - startTime），包含息屏时间，
  /// 这样专注度分母才是真实时间，而不是仅手机使用时间。
  Future<Map<String, int>> getGoalStats(int goalId) async {
    final goal = await getGoalById(goalId);
    final records = await getRecordsByGoal(goalId);

    // 目标实际总时长：endTime - startTime（包含息屏），单位毫秒
    // 目标进行中时 endTime 可能为 null，此时用 records 加总兜底
    final goalTotalTime =
        (goal != null && goal.endTime != null && goal.endTime! > goal.startTime)
            ? (goal.endTime! - goal.startTime)
            : records.fold(0, (s, r) => s + r.duration);

    if (records.isEmpty) {
      return {
        'effective': 0,
        'entertain': 0,
        'total': goalTotalTime,
        'labeled': 0
      };
    }

    // 获取记录的标签
    final recordIds = records.map((r) => r.id).toList();
    final mappings = await (select(recordLabelMappings).join([
      innerJoin(
          userLabels, userLabels.id.equalsExp(recordLabelMappings.labelId)),
    ])
          ..where(recordLabelMappings.recordId.isIn(recordIds)))
        .get();

    int effectiveTime = 0;
    int entertainTime = 0;
    final labeledRecordIds = <int>{};
    final byId = {for (final r in records) r.id: r};

    for (final row in mappings) {
      final label = row.readTable(userLabels);
      final mapping = row.readTable(recordLabelMappings);
      // 数据可能不一致（record 被删但 mapping 还在），跳过而不是抛异常
      final record = byId[mapping.recordId];
      if (record == null || !labeledRecordIds.add(mapping.recordId)) continue;

      if (label.isEffective) {
        effectiveTime += record.duration;
      } else if (label.isLeisure) {
        entertainTime += record.duration;
      }
    }

    return {
      'labeled': labeledRecordIds.length,
      'effective': effectiveTime,
      'entertain': entertainTime,
      // total 用目标实际时长（含息屏），确保专注度分母正确
      'total': goalTotalTime,
    };
  }

  /// ✅ 获取目标期间App使用时长Top 5
  Future<List<Map<String, dynamic>>> getTopAppsByGoal(int goalId) async {
    final records = await getRecordsByGoal(goalId);
    if (records.isEmpty) return [];

    // 按包名统计总时长
    final appDuration = <String, int>{};
    final appNameMap = <String, String>{};

    for (final record in records) {
      appDuration[record.packageName] =
          (appDuration[record.packageName] ?? 0) + record.duration;
      appNameMap[record.packageName] = record.appName;
    }

    // 排序取Top 5
    final sorted = appDuration.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return sorted
        .take(5)
        .map((e) => {
              'packageName': e.key,
              'appName': appNameMap[e.key]!,
              'duration': e.value,
            })
        .toList();
  }

  /// ✅ 获取自评完成率(指定时间范围内)
  Future<double> getCompletionRate(DateTime startDate, DateTime endDate) async {
    final allGoals = await getAllGoals();
    final totalGoals = allGoals
        .where((g) => g.startTime >= startDate.millisecondsSinceEpoch)
        .where((g) => g.startTime <= endDate.millisecondsSinceEpoch)
        .where((g) => g.status == 'completed')
        .toList();

    if (totalGoals.isEmpty) return 0.0;

    final completedGoals = totalGoals.where((g) => g.completed == true).length;
    return completedGoals / totalGoals.length;
  }

  /// ✅ 获取目标期间按标签分类的统计
  Future<Map<String, int>> getGoalStatsByLabel(int goalId) async {
    final records = await getRecordsByGoal(goalId);
    if (records.isEmpty) return {};

    // 获取记录的标签
    final recordIds = records.map((r) => r.id).toList();
    final mappings = await (select(recordLabelMappings).join([
      innerJoin(
          userLabels, userLabels.id.equalsExp(recordLabelMappings.labelId)),
    ])
          ..where(recordLabelMappings.recordId.isIn(recordIds)))
        .get();

    final result = <String, int>{};
    final labeledRecordIds = <int>{};

    // 统计已打标签的时长(只取每个记录的第一个标签)
    for (final row in mappings) {
      final label = row.readTable(userLabels);
      final mapping = row.readTable(recordLabelMappings);

      // 跳过已计算过的记录(防止多标签重复计算)
      if (labeledRecordIds.contains(mapping.recordId)) {
        continue;
      }
      labeledRecordIds.add(mapping.recordId);

      final record = records.firstWhere((r) => r.id == mapping.recordId);
      result[label.name] = (result[label.name] ?? 0) + record.duration;
    }

    // 统计未打标签的时长放入"其他"
    final unlabeledDuration = records
        .where((r) => !labeledRecordIds.contains(r.id))
        .fold(0, (s, r) => s + r.duration);
    if (unlabeledDuration > 0) {
      result['其他'] = (result['其他'] ?? 0) + unlabeledDuration;
    }

    return result;
  }

  // ===== 分心热力图 =====
  Future<Map<String, int>> getDistractionHeatmap({int days = 7}) =>
      _distractionBuckets(days, (t) => '${t.hour}-${t.hour + 1}');

  Future<Map<int, int>> getDistractionByDayOfWeek({int weeks = 4}) =>
      _distractionBuckets(weeks * 7, (t) => t.weekday);

  /// 按本地自然日选取时间窗，只统计已结束目标中的休闲标签。
  /// 先用联表过滤，再按小时边界切片，跨午夜的记录也能归入正确的星期。
  Future<Map<K, int>> _distractionBuckets<K>(
      int days, K Function(DateTime) keyOf) async {
    if (days <= 0) return {};
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day - days + 1)
        .millisecondsSinceEpoch;
    final end = now.millisecondsSinceEpoch;
    final r = appUsageRecords;
    final rows = await (select(r).join([
      innerJoin(goals, goals.id.equalsExp(r.goalId), useColumns: false),
      innerJoin(
          recordLabelMappings, recordLabelMappings.recordId.equalsExp(r.id),
          useColumns: false),
      innerJoin(
          userLabels, userLabels.id.equalsExp(recordLabelMappings.labelId)),
    ])
          ..where(goals.status.equals('completed') &
              r.endTime.isBiggerThanValue(start) &
              r.startTime.isSmallerThanValue(end)))
        .get();

    final result = <K, int>{};
    final counted = <int>{};
    for (final row in rows) {
      if (!row.readTable(userLabels).isLeisure) continue;
      final record = row.readTable(r);
      if (!counted.add(record.id) || record.duration <= 0) continue;
      var cursor = record.startTime < start ? start : record.startTime;
      final until = record.endTime.clamp(0, end);
      final limit = (record.startTime + record.duration).clamp(0, until);
      while (cursor < limit) {
        final local = DateTime.fromMillisecondsSinceEpoch(cursor);
        final elapsed =
            ((local.minute * 60 + local.second) * 1000) + local.millisecond;
        final next = (cursor + Duration.millisecondsPerHour - elapsed)
            .clamp(cursor, limit);
        final key = keyOf(local);
        result[key] = (result[key] ?? 0) + next - cursor;
        cursor = next;
      }
    }
    return result;
  }

  /// 获取目标统计趋势（按日期统计）
  /// 返回格式：List<Map<String, dynamic>> - 每个元素包含 date, completedCount, completionRate
  ///
  /// 按**结束时间**归组：趋势图回答的是「每天完成了多少目标」，
  /// 与统计页的完成率趋势同一口径（原来按 createdAt 归组，
  /// 同一个目标在两页会落在不同的日子）。
  Future<List<Map<String, dynamic>>> getGoalStatsTrend({int days = 30}) async {
    final now = DateTime.now();
    final startDate =
        DateTime(now.year, now.month, now.day).subtract(Duration(days: days));

    final goals = await (select(this.goals)
          ..where((g) =>
              g.status.equals('completed') &
              g.endTime.isBiggerOrEqualValue(startDate.millisecondsSinceEpoch))
          ..orderBy([(g) => OrderingTerm.asc(g.endTime)]))
        .get();

    if (goals.isEmpty) return [];

    // 按日期分组统计
    final trendMap = <String, Map<String, dynamic>>{};

    for (final goal in goals) {
      final date = DateTime.fromMillisecondsSinceEpoch(goal.endTime!);
      final dateKey = DateFormat('yyyy-MM-dd').format(date);

      if (!trendMap.containsKey(dateKey)) {
        trendMap[dateKey] = {
          'date': date,
          'completedCount': 0,
          'totalDuration': 0,
          'plannedDuration': 0,
        };
      }

      // 完成数只认用户自评：status 只表示「正常结束」，
      // 用户自评「没完成」的目标，时间照算进 total/planned
      // （时间确实发生了），但不进完成数。
      final userCompleted = goal.completed == true;
      trendMap[dateKey]!['completedCount'] =
          (trendMap[dateKey]!['completedCount'] as int) +
              (userCompleted ? 1 : 0);
      trendMap[dateKey]!['totalDuration'] =
          (trendMap[dateKey]!['totalDuration'] as int) +
              (goal.actualDuration ?? 0);
      trendMap[dateKey]!['plannedDuration'] =
          (trendMap[dateKey]!['plannedDuration'] as int) + goal.plannedDuration;
    }

    // 计算完成率并转换为列表；endTime 排序由查询保证，这里再显式排一次，
    // 防止后续改动查询顺序时悄悄变成「时间倒流」的图。
    final trend = trendMap.values.map((data) {
      final totalDuration = data['totalDuration'] as int;
      final plannedDuration = data['plannedDuration'] as int;
      // plannedDuration=0 表示自由计时目标，完成即视为 100%
      final completionRate = plannedDuration == 0
          ? (data['completedCount'] as int) > 0
              ? 100.0
              : 0.0
          : (totalDuration / plannedDuration * 100).clamp(0.0, 100.0);

      return {
        ...data,
        'completionRate': completionRate,
      };
    }).toList()
      ..sort(
          (a, b) => (a['date'] as DateTime).compareTo(b['date'] as DateTime));

    return trend;
  }

  /// 获取智能目标建议
  /// 返回格式：Map<String, dynamic> - 包含建议的最佳时长和理由
  Future<Map<String, dynamic>> getSmartGoalSuggestion() async {
    // 获取最近7天所有已完成的目标
    final now = DateTime.now();
    final startDate = now.subtract(const Duration(days: 7));

    final goals = await (select(this.goals)
          ..where((g) => g.status.equals('completed'))
          ..where((g) => g.createdAt.isBiggerThanValue(startDate))
          ..orderBy([(g) => OrderingTerm.asc(g.createdAt)]))
        .get();

    if (goals.isEmpty) {
      return {
        'suggestedDuration': 30,
        'reason': '暂无历史数据，建议从 30 分钟开始',
        'dataPoints': 0,
      };
    }

    // 计算平均实际时长和平均完成率
    final totalActualDuration =
        goals.fold<int>(0, (sum, g) => sum + (g.actualDuration ?? 0));
    final avgActualDuration = totalActualDuration ~/ goals.length;

    final totalCompletionRate = goals.fold<double>(0, (sum, g) {
      if (g.plannedDuration == 0) {
        // 自由计时目标：完成即 100%
        return sum + 100.0;
      }
      // 展示用的完成率封顶 100%：跑超了就是「完成了」，
      // 不该出现 133% 这种与「完成率」字面含义冲突的数字
      final rate =
          ((g.actualDuration ?? 0) / g.plannedDuration * 100).clamp(0.0, 100.0);
      return sum + rate;
    });
    final avgCompletionRate = totalCompletionRate / goals.length;

    // 「是否超额」要单独算一份不封顶的比值，否则封顶到 100% 之后
    // 永远到不了 120，这条建议分支就变成死代码了。
    final totalRawRate = goals.fold<double>(0, (sum, g) {
      if (g.plannedDuration == 0) return sum + 100.0;
      return sum + (g.actualDuration ?? 0) / g.plannedDuration * 100;
    });
    final avgRawRate = totalRawRate / goals.length;

    // 根据平均完成率给出建议
    int suggestedDuration;
    String reason;

    if (avgRawRate >= 120) {
      // 每次都跑超，建议直接加长
      suggestedDuration = (avgActualDuration * 1.2).round();
      reason = '你平均超额完成 ${(avgRawRate - 100).toStringAsFixed(0)}%，'
          '建议把目标时长调到 ${suggestedDuration} 分钟';
    } else if (avgRawRate >= 90) {
      // 完成率很好，建议保持
      suggestedDuration = avgActualDuration;
      reason =
          '你的平均完成率 ${(avgCompletionRate).toStringAsFixed(0)}%，表现很好！建议保持目前的时长';
    } else if (avgRawRate >= 60) {
      // 完成率一般，建议稍微减少
      suggestedDuration = (avgActualDuration * 0.9).round();
      reason =
          '你的平均完成率 ${(avgCompletionRate).toStringAsFixed(0)}%，可以尝试减少目标时长，提高完成率';
    } else {
      // 完成率偏低，建议显著减少
      suggestedDuration = (avgActualDuration * 0.7).round();
      reason =
          '你的平均完成率 ${(avgCompletionRate).toStringAsFixed(0)}%，建议缩短目标时长，从易到难循序渐进';
    }

    // 确保建议时长在合理范围内
    suggestedDuration = suggestedDuration.clamp(15, 180);

    return {
      'suggestedDuration': suggestedDuration,
      'reason': reason,
      'avgCompletionRate': avgCompletionRate,
      'avgActualDuration': avgActualDuration,
      'dataPoints': goals.length,
    };
  }

  // ===== 标签固化功能 =====

  /// 固化标签：将包名固定绑定到标签
  Future<void> pinLabel(String packageName, int labelId) async {
    await into(pinnedLabels).insertOnConflictUpdate(
      PinnedLabelsCompanion.insert(
        packageName: packageName,
        labelId: labelId,
        createdAt: DateTime.now(),
      ),
    );
  }

  /// 取消固化标签
  Future<void> unpinLabel(String packageName) async {
    await (delete(pinnedLabels)
          ..where((t) => t.packageName.equals(packageName)))
        .go();
  }

  /// 查询包名固化的标签
  Future<int?> getPinnedLabelId(String packageName) async {
    final result = await (select(pinnedLabels)
          ..where((t) => t.packageName.equals(packageName))
          ..limit(1))
        .get();
    if (result.isEmpty) return null;
    return result.first.labelId;
  }

  /// 获取所有固化标签
  Future<List<PinnedLabel>> getAllPinnedLabels() {
    return (select(pinnedLabels)
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
        .get();
  }

  /// 自动打标签：根据固化规则为未打标签的记录打标签
  Future<int> autoTagRecords(DateTime date) async {
    final start = startOfDay(date);
    final end = startOfNextDay(date);
    final startMs = start.millisecondsSinceEpoch;
    final endMs = end.millisecondsSinceEpoch;

    // 获取当天所有未打标签的记录。
    // 必须限定 UsageStats 轨道（goalId IS NULL）：固化标签是「日常习惯」
    // 规则，贴到目标监控的秒级记录上会污染目标报告的专注度统计，
    // 破坏两条数据轨相互隔离的设计。
    final allRecords = await (select(appUsageRecords)
          ..where(
            (t) =>
                t.startTime.isBiggerOrEqualValue(startMs) &
                t.startTime.isSmallerThanValue(endMs) &
                t.goalId.isNull(),
          ))
        .get();

    // 找出所有记录ID（排除已有标签的）
    final existingMappingRows = await (select(recordLabelMappings).join([
      innerJoin(appUsageRecords,
          appUsageRecords.id.equalsExp(recordLabelMappings.recordId)),
    ])
          ..where(
            appUsageRecords.startTime.isBiggerOrEqualValue(startMs) &
                appUsageRecords.startTime.isSmallerThanValue(endMs) &
                appUsageRecords.goalId.isNull(),
          ))
        .get();

    final recordIdsWithLabels = existingMappingRows
        .map((row) => row.readTable(recordLabelMappings).recordId)
        .toSet();
    final recordsWithoutLabels =
        allRecords.where((r) => !recordIdsWithLabels.contains(r.id)).toList();

    if (recordsWithoutLabels.isEmpty) return 0;

    // 批量查询固化标签
    final allPinnedLabels = await getAllPinnedLabels();
    final pinnedLabelMap = {
      for (var p in allPinnedLabels) p.packageName: p.labelId
    };

    // 批量插入标签映射。
    // 回填会对 7 天各跑一次本方法，逐条 insert 是一天几十条记录几十次
    // 往返的 N+1；这里按 drift batch 一次写入。记录已确认无标签，不需要
    // tagRecords 的先删后插。
    final recordIdsByLabel = <int, List<int>>{};
    for (final record in recordsWithoutLabels) {
      final labelId = pinnedLabelMap[record.packageName];
      if (labelId != null) {
        recordIdsByLabel.putIfAbsent(labelId, () => []).add(record.id);
      }
    }
    if (recordIdsByLabel.isEmpty) return 0;

    final taggedAt = DateTime.now();
    await batch((b) {
      for (final entry in recordIdsByLabel.entries) {
        for (final recordId in entry.value) {
          b.insert(
            recordLabelMappings,
            RecordLabelMappingsCompanion.insert(
              recordId: recordId,
              labelId: entry.key,
              taggedAt: taggedAt,
            ),
          );
        }
      }
    });
    return recordIdsByLabel.values.fold<int>(0, (sum, ids) => sum + ids.length);
  }

  // ===== 目标模板功能 =====

  /// 创建模板
  Future<int> createGoalTemplate({
    required String title,
    required int plannedDuration,
    String? notes,
  }) async {
    return await into(goalTemplates).insert(
      GoalTemplatesCompanion.insert(
        title: title,
        plannedDuration: plannedDuration,
        notes: Value(notes),
        usageCount: const Value(0),
        createdAt: DateTime.now(),
      ),
    );
  }

  /// 删除模板
  Future<void> deleteGoalTemplate(int id) async {
    await (delete(goalTemplates)..where((t) => t.id.equals(id))).go();
  }

  /// 获取所有模板
  Future<List<GoalTemplate>> getAllGoalTemplates() {
    return (select(goalTemplates)
          ..orderBy([(t) => OrderingTerm.desc(t.usageCount)]))
        .get();
  }

  /// 使用模板（增加使用次数）
  Future<void> useGoalTemplate(int id) async {
    final template = await getGoalTemplateById(id);
    if (template != null) {
      await (update(goalTemplates)..where((t) => t.id.equals(id))).write(
        GoalTemplatesCompanion(usageCount: Value(template.usageCount + 1)),
      );
    }
  }

  /// 根据ID查询模板
  Future<GoalTemplate?> getGoalTemplateById(int id) {
    return (select(goalTemplates)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
  }

  // ===== 标签管理辅助方法 =====

  /// 清除所有数据(保留预设标签)
  Future<void> clearAllData() => transaction(() async {
        await delete(pinnedLabels).go();
        await delete(goalTemplates).go();
        // 删除所有记录-标签映射
        await delete(recordLabelMappings).go();

        // 删除所有使用记录
        await delete(appUsageRecords).go();

        // 删除所有每日统计
        await delete(dailyStats).go();

        // 删除所有目标
        await delete(goals).go();

        // 删除所有非预设标签
        await (delete(userLabels)..where((t) => t.isPreset.equals(false))).go();

        // 保留自增序列，避免在途的原生写入命中新目标。
      });

  /// 添加标签
  Future<void> addLabel(UserLabelsCompanion label) async {
    await into(userLabels).insert(label);
  }

  /// 获取标签统计(按使用次数)
  Future<Map<String, int>> getLabelStats() async {
    final mappings = await select(recordLabelMappings).get();

    final stats = <String, int>{};
    for (final mapping in mappings) {
      final labelId = mapping.labelId.toString();
      stats[labelId] = (stats[labelId] ?? 0) + 1;
    }

    return stats;
  }
}

// Provider
final databaseProvider = Provider<AppDatabase>((ref) {
  throw UnimplementedError('Override in main');
});

/// 清除本机数据期间暂时卸载聊天页，避免未完成的回复再次写入本地。
final clearingDataProvider = StateProvider<bool>((ref) => false);

/// 导出时使用的轻量标签信息（只保留分析需要的两个字段）
class RecordLabelInfo {
  final String name;
  final bool isEffective;

  const RecordLabelInfo({required this.name, required this.isEffective});
}
