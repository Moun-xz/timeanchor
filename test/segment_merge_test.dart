import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/features/timeline/widgets/timeline_gantt.dart';

/// 用非零起点构造记录：mergeSegmentsForDisplay 会丢弃 startTime<=0 的条目，
/// 所以测试用一个偏移基准（epoch 2026-10-21 00:00 之后）来表达「相对秒」。
const int base = 1000000;

AppUsageRecord rec(int id, int start, int end) => AppUsageRecord(
      id: id,
      packageName: 'com.a',
      appName: 'A',
      appCategory: 'other',
      date: DateTime(2026, 10, 21),
      startTime: base + start,
      endTime: base + end,
      duration: end - start,
      launchCount: 1,
      goalId: null,
    );

void main() {
  group('mergeSegmentsForDisplay', () {
    test('相邻碎片 gap 小于 90 秒被合并', () {
      // 0-10min, 10min+60s-20min → 合并成 0-20
      final out = mergeSegmentsForDisplay([
        rec(1, 0, 10 * 60000),
        rec(2, 11 * 60000, 20 * 60000),
      ]);
      expect(out.length, 1);
      expect(out.first.start, base + 0);
      expect(out.first.end, base + 20 * 60000);
    });

    test('3 分钟 gap 仍视为连续使用，合并成一段', () {
      final out = mergeSegmentsForDisplay([
        rec(1, 0, 10 * 60000),
        rec(2, 13 * 60000, 20 * 60000),
      ]);
      expect(out.length, 1);
      expect(out.first.records.length, 2);
      expect(out.first.duration, 17 * 60000);
    });

    test('离开超过 5 分钟不合并，避免伪造长时间使用', () {
      // 0-10min, 16min-40min → 不合并
      final out = mergeSegmentsForDisplay([
        rec(1, 0, 10 * 60000),
        rec(2, 16 * 60000, 40 * 60000),
      ]);
      expect(out.length, 2);
    });

    test('恰好 90 秒 gap 仍然合并（阈值是 <=）', () {
      final out = mergeSegmentsForDisplay([
        rec(1, 0, 10 * 60000),
        rec(2, 11 * 60000 + 30000, 30 * 60000),
      ]);
      expect(out.length, 1);
      expect(out.first.end, base + 30 * 60000);
    });

    test('乱序输入会被排序后再合并', () {
      final out = mergeSegmentsForDisplay([
        rec(2, 10 * 60000 + 1000, 20 * 60000),
        rec(1, 0, 10 * 60000),
      ]);
      expect(out.length, 1);
      expect(out.first.start, base + 0);
      expect(out.first.first.id, 1);
    });

    test('非法记录（起止倒挂 / 起点为 0）被丢弃', () {
      final out = mergeSegmentsForDisplay([
        rec(1, 0, 10 * 60000), // 合法（base>0）
        AppUsageRecord(
          id: 2,
          packageName: 'com.a',
          appName: 'A',
          appCategory: 'other',
          date: DateTime(2026, 10, 21),
          startTime: 100,
          endTime: 50, // 倒挂，丢弃
          duration: 0,
          launchCount: 1,
          goalId: null,
        ),
        AppUsageRecord(
          id: 3,
          packageName: 'com.a',
          appName: 'A',
          appCategory: 'other',
          date: DateTime(2026, 10, 21),
          startTime: 0,
          endTime: 1000, // startTime == 0，丢弃
          duration: 1000,
          launchCount: 1,
          goalId: null,
        ),
      ]);
      expect(out.length, 1);
      expect(out.first.first.id, 1);
    });

    test('合并段保留第一条记录作为 first（打标签时取 sourceIds 用）', () {
      final out = mergeSegmentsForDisplay([
        rec(1, 1000, 2000),
        rec(2, 3000, 4000),
      ]);
      expect(out.length, 1);
      expect(out.first.first.id, 1);
    });
  });

  group('solidUsageRanges', () {
    // 甘特条画法：「跨度」画半透明窗口，「实际使用」画窗口内的实色块。
    // 这里锁住实色块区间的计算口径——实色总宽必须等于实际使用时长，
    // 间隙（合并窗口里的空洞）必须透出底色。

    test('单条记录：整段都是实色（窗口 == 记录）', () {
      final seg = mergeSegmentsForDisplay([rec(1, 0, 10 * 60000)]).first;
      final ranges = solidUsageRanges(
          seg, base + 0, base + 10 * 60000);
      expect(ranges, [
        (base + 0, base + 10 * 60000),
      ]);
    });

    test('合并段的间隙不画实色，如实透出', () {
      // 0-5min + 10-15min（gap 5min ≤ 阈值，合并为跨度 0-15min）
      final seg = mergeSegmentsForDisplay([
        rec(1, 0, 5 * 60000),
        rec(2, 10 * 60000, 15 * 60000),
      ]).first;
      expect(seg.duration, 10 * 60000); // 实际 10 分钟
      final ranges =
          solidUsageRanges(seg, base + 0, base + 15 * 60000);
      expect(ranges, [
        (base + 0, base + 5 * 60000),
        (base + 10 * 60000, base + 15 * 60000),
      ]);
    });

    test('相接的记录并成一块（零间隙合并，不留伪缝隙）', () {
      final seg = mergeSegmentsForDisplay([
        rec(1, 0, 5 * 60000),
        rec(2, 5 * 60000, 10 * 60000),
      ]).first;
      final ranges =
          solidUsageRanges(seg, base + 0, base + 10 * 60000);
      expect(ranges.length, 1);
      expect(ranges.single, (base + 0, base + 10 * 60000));
    });

    test('重叠的记录并成一块，end 取最大值', () {
      final seg = mergeSegmentsForDisplay([
        rec(1, 0, 6 * 60000),
        rec(2, 5 * 60000, 10 * 60000),
      ]).first;
      final ranges =
          solidUsageRanges(seg, base + 0, base + 10 * 60000);
      expect(ranges.length, 1);
      expect(ranges.single, (base + 0, base + 10 * 60000));
    });

    test('裁剪到可视窗口：窗口外的部分不返回', () {
      final seg = mergeSegmentsForDisplay([
        rec(1, 0, 5 * 60000),
        rec(2, 10 * 60000, 15 * 60000),
      ]).first;
      // 只看 7min 之后的窗口：第一块被裁掉，只剩第二块
      final ranges =
          solidUsageRanges(seg, base + 7 * 60000, base + 15 * 60000);
      expect(ranges, [
        (base + 10 * 60000, base + 15 * 60000),
      ]);
    });
  });
}
