import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/utils/focus_level.dart';

void main() {
  group('FocusLevel.of', () {
    test('阈值边界：0.8/0.6 是分界，含等于归上一档', () {
      expect(FocusLevel.of(1.0), FocusLevel.excellent);
      expect(FocusLevel.of(0.8), FocusLevel.excellent);
      expect(FocusLevel.of(0.79), FocusLevel.moderate);
      expect(FocusLevel.of(0.6), FocusLevel.moderate);
      expect(FocusLevel.of(0.59), FocusLevel.poor);
      expect(FocusLevel.of(0.0), FocusLevel.poor);
    });

    test('越界值不会崩（>1 或 <0）', () {
      expect(FocusLevel.of(5.0), FocusLevel.excellent);
      expect(FocusLevel.of(-1.0), FocusLevel.poor);
    });
  });
}
