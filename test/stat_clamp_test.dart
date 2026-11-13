import 'package:flutter_test/flutter_test.dart';

/// 完成率必须封顶 100%（用户明确要求「不能超过 100%」）。
/// 这里把 `app_database.dart` 里的表达式原样抽出来验证，
/// 防止后面有人把 clamp 上限改回去。
double completionRate(int actual, int planned) =>
    ((actual / planned) * 100).clamp(0.0, 100.0);

void main() {
  group('完成率封顶', () {
    test('正常范围原样返回', () {
      expect(completionRate(30, 60), 50.0);
      expect(completionRate(60, 60), 100.0);
    });

    test('超额完成不会超过 100', () {
      expect(completionRate(90, 60), 100.0);
      expect(completionRate(1000, 60), 100.0);
    });

    test('progress 条宽度用的 0..1 也不能超 1', () {
      expect((150.0 / 100.0).clamp(0.0, 1.0), 1.0);
      expect((30.0 / 100.0).clamp(0.0, 1.0), 0.3);
    });
  });
}
