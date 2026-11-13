import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/core/utils/label_semantics.dart';

UserLabel label({required String name, required bool isEffective}) => UserLabel(
      id: 1,
      name: name,
      emoji: 'x',
      color: 0xFF000000,
      isPreset: true,
      isEffective: isEffective,
      sortOrder: 0,
    );

void main() {
  group('LabelSemantics', () {
    test('有效标签算 productive，不算 leisure/neutral', () {
      final l = label(name: '学习', isEffective: true);
      expect(l.isProductive, isTrue);
      expect(l.isLeisure, isFalse);
      expect(l.isNeutral, isFalse);
    });

    test('休息/其他是中性，不计入任何一侧', () {
      for (final name in ['休息', '其他']) {
        final l = label(name: name, isEffective: false);
        expect(l.isNeutral, isTrue, reason: name);
        expect(l.isLeisure, isFalse, reason: name);
        expect(l.isProductive, isFalse, reason: name);
      }
    });

    test('非有效且非中性 = leisure（含用户自建标签，不看名字）', () {
      // 关键：判定走 isEffective 语义，用户把「娱乐」改名成任何东西结果都一样
      for (final name in ['娱乐', '刷视频', '打游戏', '随便什么名字']) {
        final l = label(name: name, isEffective: false);
        expect(l.isLeisure, isTrue, reason: name);
      }
    });

    test('用户改名不会改变归类（防名字硬编码回归）', () {
      final before = label(name: '娱乐', isEffective: false);
      final after = label(name: '摸鱼', isEffective: false);
      expect(before.isLeisure, after.isLeisure);
    });
  });
}
