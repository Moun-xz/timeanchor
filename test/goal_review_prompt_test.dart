import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/services/llm_service.dart';

/// 目标复盘 prompt 构建的单测。
///
/// 提示词是产品行为的一部分：用户点 👎 之后，下一次生成必须注入
/// 「上版太空泛」的改写要求——这是反馈闭环承诺的实际实现，
/// 用单测锁住，改提示词时不会悄悄把闭环改丢。
void main() {
  const base = (
    goalName: '写两小时课程论文',
    totalMinutes: 120,
    effectiveMinutes: 80,
    screenOffMinutes: 15,
    topDistractionApps: <String>['抖音(9分钟)'],
    topEffectiveApps: <String>['学习通(99分钟)'],
  );

  test('正常复盘：包含目标数据，不含点踩提示', () {
    final prompt = buildGoalReviewPrompt(
      goalName: base.goalName,
      totalMinutes: base.totalMinutes,
      effectiveMinutes: base.effectiveMinutes,
      screenOffMinutes: base.screenOffMinutes,
      topDistractionApps: base.topDistractionApps,
      topEffectiveApps: base.topEffectiveApps,
    );

    expect(prompt, contains('写两小时课程论文'));
    expect(prompt, contains('120 分钟'));
    expect(prompt, contains('抖音(9分钟)'));
    expect(prompt, isNot(contains('没帮助')));
  });

  test('上版被点踩：注入更具体的改写要求', () {
    final prompt = buildGoalReviewPrompt(
      goalName: base.goalName,
      totalMinutes: base.totalMinutes,
      effectiveMinutes: base.effectiveMinutes,
      screenOffMinutes: base.screenOffMinutes,
      topDistractionApps: base.topDistractionApps,
      topEffectiveApps: base.topEffectiveApps,
      lastReviewDisliked: true,
    );

    expect(prompt, contains('没帮助'));
    // 改写要求必须指向具体数字，不许再套话
    expect(prompt, contains('具体数字'));
  });

  test('息屏时间会从手机使用时间中扣除', () {
    final prompt = buildGoalReviewPrompt(
      goalName: 't',
      totalMinutes: 100,
      effectiveMinutes: 50,
      screenOffMinutes: 30,
      topDistractionApps: const [],
      topEffectiveApps: const [],
    );

    expect(prompt, contains('手机使用时间：70 分钟'));
  });

  test('包名形式的 app 名不会原样进 prompt（隐私政策承诺不发包名）', () {
    final prompt = buildGoalReviewPrompt(
      goalName: 't',
      totalMinutes: 60,
      effectiveMinutes: 30,
      screenOffMinutes: 0,
      topDistractionApps: const ['com.tencent.mm', '抖音'],
      topEffectiveApps: const ['com.example.study'],
    );

    expect(prompt, isNot(contains('com.tencent.mm')));
    expect(prompt, isNot(contains('com.example.study')));
    expect(prompt, contains('未知应用'));
    expect(prompt, contains('抖音'));
  });

  test('appLabelForPrompt 只认包名形态，正常显示名不动', () {
    expect(appLabelForPrompt('com.tencent.mm'), '未知应用');
    expect(appLabelForPrompt('com.baidu.input_mi'), '未知应用');
    expect(appLabelForPrompt('微信'), '微信');
    expect(appLabelForPrompt('bilibili'), 'bilibili');
    expect(appLabelForPrompt('QQ邮箱'), 'QQ邮箱');
  });
}
