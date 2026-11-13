import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/core/services/usage_stats_service.dart';

/// 重建缩短守卫的单测。
///
/// 背景：ROM（尤其 MIUI/HyperOS）的 UsageEvents 缓冲会被裁剪/节流，
/// 同一天晚些时候重建可能拿回更少的事件。原实现会直接清库重写，
/// 把已同步到的时间整段抹掉——「同步之后刷新，时间就消失了」的根源。
/// 守卫必须在「残缺事件流」面前保住库内好数据，同时不能把尾部会话的
/// 正常推进/锁屏拆分误判为丢失。
void main() {
  const base = 1791800000000; // 任意足够大的毫秒基準，测试用相对量表达

  AppUsageRecord existingRec(int id, String pkg, int start, int end) =>
      AppUsageRecord(
        id: id,
        packageName: pkg,
        appName: pkg,
        appCategory: 'other',
        date: DateTime.fromMillisecondsSinceEpoch(base),
        startTime: base + start,
        endTime: base + end,
        duration: end - start,
        launchCount: 1,
        goalId: null,
      );

  AppUsageRecordsCompanion incomingRec(String pkg, int start, int end) =>
      AppUsageRecordsCompanion.insert(
        packageName: pkg,
        appName: pkg,
        appCategory: Value('other'),
        startTime: base + start,
        endTime: base + end,
        duration: end - start,
        date: DateTime.fromMillisecondsSinceEpoch(base),
        launchCount: const Value(1),
      );

  test('上次同步前已完结的会话一致 → 不拒绝', () {
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
      existingRec(2, 'com.b', 40 * 60000, 60 * 60000),
    ];
    final incoming = [
      incomingRec('com.a', 0, 30 * 60000),
      incomingRec('com.b', 40 * 60000, 60 * 60000),
    ];
    // 上次同步发生在 3 小时前，两组会话都早已完结
    expect(
      wouldLoseUsageData(existing, incoming,
          lastSyncMs: base + 3 * 3600000),
      isFalse,
    );
  });

  test('ROM 丢事件（上次同步前的会话整段缺失）→ 拒绝重建', () {
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
      existingRec(2, 'com.b', 40 * 60000, 70 * 60000),
    ];
    // 这次事件流里 com.a 的会话整段没了
    final incoming = [
      incomingRec('com.b', 40 * 60000, 70 * 60000),
    ];
    expect(
      wouldLoseUsageData(existing, incoming,
          lastSyncMs: base + 3 * 3600000),
      isTrue,
    );
  });

  test('新事件到来（记录数变多）→ 不拒绝', () {
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
    ];
    final incoming = [
      incomingRec('com.a', 0, 30 * 60000),
      incomingRec('com.b', 40 * 60000, 70 * 60000),
    ];
    expect(
      wouldLoseUsageData(existing, incoming,
          lastSyncMs: base + 3 * 3600000),
      isFalse,
    );
  });

  test('新事件与旧事件丢失并存 → 仍然拒绝（条数变多不是免检牌）', () {
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
      existingRec(2, 'com.b', 40 * 60000, 70 * 60000),
    ];
    // com.b 丢了，但来了两条新会话——条数相等也不能漏判
    final incoming = [
      incomingRec('com.a', 0, 30 * 60000),
      incomingRec('com.c', 80 * 60000, 100 * 60000),
      incomingRec('com.d', 110 * 60000, 130 * 60000),
    ];
    expect(
      wouldLoseUsageData(existing, incoming,
          lastSyncMs: base + 3 * 3600000),
      isTrue,
    );
  });

  test('历史重复插入的脏数据（同键多条）按最大时长比对 → 可自愈不误杀', () {
    // 旧版本 bug 曾把同一段会话插入两次
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
      existingRec(2, 'com.a', 0, 30 * 60000),
    ];
    final incoming = [
      incomingRec('com.a', 0, 30 * 60000),
    ];
    expect(
      wouldLoseUsageData(existing, incoming,
          lastSyncMs: base + 3 * 3600000),
      isFalse,
    );
  });

  test('尾部会话锁屏拆分（上次同步后仍进行中）→ 不拒绝', () {
    // 上次同步在 118 分钟处：com.c 是当时的尾部会话（60→118）
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
      existingRec(2, 'com.c', 60 * 60000, 118 * 60000),
    ];
    // 现在事件流显示 com.c 在 100 分钟处被锁屏拆开：
    // 原会话截短到 100，解锁后又起了新的一段。
    // 若把旧尾部会话参与判定会误判丢了 18 分钟。
    final incoming = [
      incomingRec('com.a', 0, 30 * 60000),
      incomingRec('com.c', 60 * 60000, 100 * 60000),
      incomingRec('com.c', 105 * 60000, 123 * 60000),
    ];
    expect(
      wouldLoseUsageData(existing, incoming,
          lastSyncMs: base + 118 * 60000),
      isFalse,
    );
  });

  test('丢失量在容差内（碎片噪声）→ 不拒绝', () {
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
      existingRec(2, 'com.b', 40 * 60000, 60 * 60000),
    ];
    // com.b 结束点早了 30 秒
    final incoming = [
      incomingRec('com.a', 0, 30 * 60000),
      incomingRec('com.b', 40 * 60000, 59 * 60000 + 500 * 1000),
    ];
    expect(
      wouldLoseUsageData(existing, incoming,
          lastSyncMs: base + 3 * 3600000),
      isFalse,
    );
  });

  test('首次同步（无上次写入时间）→ 一律放行', () {
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
    ];
    final incoming = <AppUsageRecordsCompanion>[];
    expect(
      wouldLoseUsageData(existing, incoming, lastSyncMs: 0),
      isFalse,
    );
  });

  test('空事件流抹掉已有数据 → 拒绝（保住库内记录）', () {
    final existing = [
      existingRec(1, 'com.a', 0, 30 * 60000),
    ];
    expect(
      wouldLoseUsageData(existing, <AppUsageRecordsCompanion>[],
          lastSyncMs: base + 3 * 3600000),
      isTrue,
    );
  });
}
