import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/utils/time_formatter.dart';

void main() {
  group('formatDurationShort (int 毫秒扩展)', () {
    test('整小时/整分钟/混合/不足 1 分钟', () {
      // 3 小时 26 分 = 12360000 ms
      expect((3 * 60 + 26) * 60000, 12360000);
      expect(12360000.formatDurationShort(), '3小时26分');
      expect((3 * 60 + 26) * 60000, 12360000); // sanity
      expect(3600000.formatDurationShort(), '1小时');
      expect((45 * 60000).formatDurationShort(), '45分钟');
      expect((30 * 1000).formatDurationShort(), '不足 1 分钟');
      expect(0.formatDurationShort(), '不足 1 分钟');
    });

    test('formatDuration 完整写法', () {
      expect(5400000.formatDuration(), '1 小时 30 分钟');
      expect(60000.formatDuration(), '1 分钟');
      expect(30000.formatDuration(), '不足 1 分钟');
      expect(0.formatDuration(), '0 分钟');
      expect((-1000).formatDuration(), '0 分钟');
    });
  });
}
