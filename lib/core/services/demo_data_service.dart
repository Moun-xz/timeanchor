import 'package:drift/drift.dart' show Value;
import 'package:shared_preferences/shared_preferences.dart';
import '../accounts/profile.dart';

import '../database/app_database.dart';
import '../utils/app_logger.dart';
import '../utils/label_semantics.dart';

/// 演示数据注入服务（评审/答辩用）。
///
/// 一键生成最近 7 天的「目标 + 目标内使用记录 + 标签」，让目标列表、
/// 目标报告、专注度分析、趋势统计、目标历史这些核心卖点立刻有内容可看，
/// 而不需要提前几天养真实数据。
///
/// ⚠️ 设计约束：演示数据**只走目标轨道**（goalId != NULL），绝不写
/// UsageStats 轨道。时间轴每次启动都会从系统事件流完整重建最近 7 天的
/// UsageStats 记录（见 TimelinePage._backfillRecentDays），写进去的
/// 伪造记录会在下次同步时被清掉；而目标轨道不受同步影响，数据稳定。
/// 全天时间轴的演示依赖真实权限数据，本来也不该伪造。
class DemoDataService {
  DemoDataService._();

  static String get _flagKey => Profile.key('demo_data_injected_v1');

  /// 是否已经注入过演示数据（防止重复注入造成数字翻倍）。
  static Future<bool> isInjected() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_flagKey) ?? false;
    } catch (_) {
      // 测试/无平台通道环境读不到偏好，当作未注入
      return false;
    }
  }

  static Future<void> _markInjected() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_flagKey, true);
    } catch (_) {
      // 标记写失败只是可能重复注入，不阻塞
    }
  }

  /// 注入演示数据，返回创建的目标数。
  ///
  /// 标签复用现有预设（第一个「有效」标签 + 第一个「休闲」标签），
  /// 没有标签时记录保持无标签——不影响注入，只影响专注度展示。
  static Future<int> inject(AppDatabase db) async {
    final labels = await db.getAllLabels();
    final effList = labels.where((l) => l.isEffective).toList();
    final leiList = labels.where((l) => l.isLeisure).toList();
    final effectiveLabel = effList.isEmpty ? null : effList.first;
    final leisureLabel = leiList.isEmpty ? null : leiList.first;

    final now = DateTime.now();
    var created = 0;

    for (final blueprint in _blueprints) {
      final day = DateTime(now.year, now.month, now.day - blueprint.daysAgo);
      final goalId = await _createGoal(db, blueprint, day);
      if (goalId == null) continue;
      created++;
      await _createRecords(db, goalId, blueprint, day,
          effectiveLabelId: effectiveLabel?.id,
          leisureLabelId: leisureLabel?.id);
    }

    await _markInjected();
    AppLogger.info('Demo data injected: $created goals', 'Demo');
    return created;
  }

  static Future<int?> _createGoal(
      AppDatabase db, _DemoGoal g, DateTime day) async {
    final start = DateTime(day.year, day.month, day.day, g.startHour,
        g.startMinute);
    final end = start.add(Duration(minutes: g.actualDuration));
    try {
      return await db.into(db.goals).insert(GoalsCompanion.insert(
            title: g.title,
            plannedDuration: g.plannedDuration,
            startTime: start.millisecondsSinceEpoch,
            status: g.status,
            createdAt: start,
            endTime: Value(end.millisecondsSinceEpoch),
            actualDuration: Value(g.actualDuration),
            completed: Value(g.completed),
            userNote: Value(g.note),
          ));
    } catch (e) {
      AppLogger.error('Demo goal insert failed: ${g.title}', e, null, 'Demo');
      return null;
    }
  }

  static Future<void> _createRecords(
    AppDatabase db,
    int goalId,
    _DemoGoal g,
    DateTime day, {
    int? effectiveLabelId,
    int? leisureLabelId,
  }) async {
    final start0 = DateTime(day.year, day.month, day.day, g.startHour,
        g.startMinute);
    var cursor = start0;
    final ids = <int>[];

    for (final seg in g.segments) {
      final segStart = cursor.add(Duration(minutes: seg.gapBeforeMin));
      final segEnd = segStart.add(Duration(minutes: seg.durationMin));
      try {
        final id = await db.into(db.appUsageRecords).insert(
              AppUsageRecordsCompanion.insert(
                packageName: seg.packageName,
                appName: seg.appName,
                appCategory: Value(seg.category),
                startTime: segStart.millisecondsSinceEpoch,
                endTime: segEnd.millisecondsSinceEpoch,
                duration: seg.durationMin * 60000,
                date: DateTime(day.year, day.month, day.day),
                launchCount: const Value(1),
                goalId: Value(goalId),
              ),
            );
        ids.add(id);
      } catch (e) {
        AppLogger.error('Demo record insert failed: ${seg.appName}', e, null,
            'Demo');
      }
      cursor = segEnd;
    }

    // 给记录贴标签，专注度分析才有内容可展示。
    // 一条记录一个标签：有效类记录贴「有效」标签，分心类贴「休闲」标签。
    if (effectiveLabelId != null || leisureLabelId != null) {
      for (var i = 0; i < g.segments.length && i < ids.length; i++) {
        final labelId = g.segments[i].isDistraction
            ? (leisureLabelId ?? effectiveLabelId)
            : (effectiveLabelId ?? leisureLabelId);
        if (labelId == null) break;
        try {
          await db.tagRecords(recordIds: [ids[i]], labelId: labelId);
        } catch (e) {
          AppLogger.error('Demo tag failed', e, null, 'Demo');
        }
      }
    }
  }
}

/// 一天的演示目标蓝图
class _DemoGoal {
  const _DemoGoal({
    required this.daysAgo,
    required this.title,
    required this.plannedDuration,
    required this.actualDuration,
    required this.startHour,
    this.startMinute = 0,
    this.status = 'completed',
    this.completed = true,
    this.note,
    required this.segments,
  });

  final int daysAgo;
  final String title;
  final int plannedDuration; // 0 = 自由计时
  final int actualDuration;
  final int startHour;
  final int startMinute;
  final String status;
  final bool? completed;
  final String? note;
  final List<_DemoSegment> segments;
}

class _DemoSegment {
  const _DemoSegment({
    required this.packageName,
    required this.appName,
    required this.category,
    required this.durationMin,
    this.gapBeforeMin = 0,
    this.isDistraction = false,
  });

  final String packageName;
  final String appName;
  final String category;
  final int durationMin;

  /// 与上一段的间隔（分钟）；第一段相对目标开始时间
  final int gapBeforeMin;
  final bool isDistraction;
}

// 7 天蓝图：覆盖好/差/自由计时/被替换四种形态，
// 「课程论文写作」出现两次，让目标历史趋势页有纵向数据。
// 时长设计成段落之和 ≤ 计划时长，专注度算出来有层次。
const List<_DemoGoal> _blueprints = [
  _DemoGoal(
    daysAgo: 1,
    title: '课程论文写作',
    plannedDuration: 120,
    actualDuration: 119,
    startHour: 14,
    note: '下午状态不错，中间刷了一会儿短视频就拉回来了',
    segments: [
      _DemoSegment(
          packageName: 'com.chaoxing.mobile',
          appName: '学习通',
          category: 'study',
          durationMin: 36,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'com.android.chrome',
          appName: 'Chrome',
          category: 'browser',
          durationMin: 12,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'com.ss.android.ugc.aweme',
          appName: '抖音',
          category: 'video',
          durationMin: 9,
          gapBeforeMin: 0,
          isDistraction: true),
      _DemoSegment(
          packageName: 'com.chaoxing.mobile',
          appName: '学习通',
          category: 'study',
          durationMin: 58,
          gapBeforeMin: 4),
    ],
  ),
  _DemoGoal(
    daysAgo: 2,
    title: '背单词',
    plannedDuration: 0, // 自由计时
    actualDuration: 41,
    startHour: 8,
    startMinute: 30,
    segments: [
      _DemoSegment(
          packageName: 'com.tencent.weread',
          appName: '微信读书',
          category: 'study',
          durationMin: 35,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'com.ss.android.ugc.aweme',
          appName: '抖音',
          category: 'video',
          durationMin: 6,
          gapBeforeMin: 0,
          isDistraction: true),
    ],
  ),
  _DemoGoal(
    daysAgo: 3,
    title: '刷高数题',
    plannedDuration: 90,
    actualDuration: 88,
    startHour: 19,
    startMinute: 30,
    completed: false,
    note: '开局一把排位就没忍住',
    segments: [
      _DemoSegment(
          packageName: 'com.chaoxing.mobile',
          appName: '学习通',
          category: 'study',
          durationMin: 25,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'com.tencent.tmgp.sgame',
          appName: '王者荣耀',
          category: 'game',
          durationMin: 28,
          gapBeforeMin: 3,
          isDistraction: true),
      _DemoSegment(
          packageName: 'com.ss.android.ugc.aweme',
          appName: '抖音',
          category: 'video',
          durationMin: 15,
          gapBeforeMin: 2,
          isDistraction: true),
      _DemoSegment(
          packageName: 'com.chaoxing.mobile',
          appName: '学习通',
          category: 'study',
          durationMin: 10,
          gapBeforeMin: 5),
    ],
  ),
  _DemoGoal(
    daysAgo: 4,
    title: '课程论文写作',
    plannedDuration: 120,
    actualDuration: 35,
    startHour: 10,
    status: 'cancelled',
    completed: null,
    note: '中途被叫去开会，改成了下午另开一个目标',
    segments: [
      _DemoSegment(
          packageName: 'com.chaoxing.mobile',
          appName: '学习通',
          category: 'study',
          durationMin: 20,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'com.tencent.mm',
          appName: '微信',
          category: 'social',
          durationMin: 15,
          gapBeforeMin: 0,
          isDistraction: true),
    ],
  ),
  _DemoGoal(
    daysAgo: 5,
    title: '写实验报告',
    plannedDuration: 60,
    actualDuration: 53,
    startHour: 15,
    segments: [
      _DemoSegment(
          packageName: 'cn.wps.moffice_eng',
          appName: 'WPS Office',
          category: 'productivity',
          durationMin: 45,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'com.netease.cloudmusic',
          appName: '网易云音乐',
          category: 'audio',
          durationMin: 8,
          gapBeforeMin: 0),
    ],
  ),
  _DemoGoal(
    daysAgo: 6,
    title: '英语精读',
    plannedDuration: 45,
    actualDuration: 42,
    startHour: 20,
    startMinute: 10,
    completed: false,
    segments: [
      _DemoSegment(
          packageName: 'com.android.chrome',
          appName: 'Chrome',
          category: 'browser',
          durationMin: 30,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'tv.danmaku.bili',
          appName: '哔哩哔哩',
          category: 'video',
          durationMin: 12,
          gapBeforeMin: 0,
          isDistraction: true),
    ],
  ),
  _DemoGoal(
    daysAgo: 7,
    title: '文献调研',
    plannedDuration: 90,
    actualDuration: 75,
    startHour: 9,
    startMinute: 40,
    note: '查文献意外地专注',
    segments: [
      _DemoSegment(
          packageName: 'com.android.chrome',
          appName: 'Chrome',
          category: 'browser',
          durationMin: 55,
          gapBeforeMin: 0),
      _DemoSegment(
          packageName: 'com.chaoxing.mobile',
          appName: '学习通',
          category: 'study',
          durationMin: 20,
          gapBeforeMin: 0),
    ],
  ),
];
