import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'dart:convert';
import '../../core/database/app_database.dart';
import '../../core/constants/app_constants.dart';
import '../../core/services/app_category.dart';

/// 数据导出页面
class DataExportPage extends ConsumerWidget {
  const DataExportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('数据导出'),
        elevation: 0,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 说明文字
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color:
                      theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '导出的数据仅包含本地存储的信息,不会上传到任何服务器',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),

              // 导出格式选择
              Text(
                '导出格式',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),

              // CSV 导出
              _ExportOption(
                icon: Icons.table_chart,
                title: 'CSV 格式',
                description: '适合用 Excel 或其他表格软件打开',
                color: Colors.green,
                onTap: () => _exportCSV(context, ref, theme),
              ),
              const SizedBox(height: 12),

              // JSON 导出
              _ExportOption(
                icon: Icons.code,
                title: 'JSON 格式',
                description: '适合开发者或程序处理',
                color: Colors.blue,
                onTap: () => _exportJSON(context, ref, theme),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// CSV 单元格转义：统一加双引号，内部引号翻倍。
  /// 不加转义时，App 名称里出现逗号（例如「微信,分身」）会把一行拆成两列。
  static String _cell(String value) {
    final escaped = value.replaceAll('"', '""');
    return '"$escaped"';
  }

  /// 导出为 CSV 格式
  Future<void> _exportCSV(
      BuildContext context, WidgetRef ref, ThemeData theme) async {
    try {
      final db = ref.read(databaseProvider);

      // 显示加载对话框
      if (!context.mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => Center(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(
                    '正在导出...',
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 获取记录、目标与标签映射
      final records = await db.getAllRecords();
      final goals = await db.getAllGoals();
      final labelMap = await db.getRecordLabelsMap();

      final goalTitleById = <int, String>{
        for (final g in goals) g.id: g.title,
      };

      // 按开始时间升序，便于直接做时间序列分析
      final sorted = [...records]
        ..sort((a, b) => a.startTime.compareTo(b.startTime));

      // 生成 CSV 内容
      final csv = [
        '记录ID,日期,App名称,包名,类别,类别码,开始时间,结束时间,时长(分钟),时长(秒),数据轨,目标ID,目标名称,标签,是否有效,启动次数',
        ...sorted.map((r) {
          final labels = labelMap[r.id] ?? const <RecordLabelInfo>[];
          final goalId = r.goalId;

          // 历史数据里目标轨的类别可能落在 other，导出时按包名补判一次，
          // 保证早期采集的数据也能进入分类统计
          final category =
              (r.appCategory.isEmpty || r.appCategory == AppCategory.other)
                  ? AppCategory.classify(r.packageName)
                  : r.appCategory;

          final effectiveText = labels.isEmpty
              ? '未标注'
              : (labels.any((l) => l.isEffective) ? '是' : '否');

          return [
            '${r.id}',
            _cell(DateFormat('yyyy-MM-dd').format(r.date)),
            _cell(r.appName),
            _cell(r.packageName),
            _cell(AppCategory.labelOf(category)),
            _cell(category),
            _cell(DateFormat('yyyy-MM-dd HH:mm:ss')
                .format(DateTime.fromMillisecondsSinceEpoch(r.startTime))),
            _cell(DateFormat('yyyy-MM-dd HH:mm:ss')
                .format(DateTime.fromMillisecondsSinceEpoch(r.endTime))),
            (r.duration / 60000).toStringAsFixed(2),
            (r.duration / 1000).toStringAsFixed(3),
            _cell(goalId == null ? '全天统计' : '目标监控'),
            goalId == null ? '' : '$goalId',
            _cell(goalId == null ? '' : (goalTitleById[goalId] ?? '')),
            _cell(labels.map((l) => l.name).join('|')),
            _cell(effectiveText),
            '${r.launchCount}',
          ].join(',');
        }),
      ].join('\n');

      // 保存文件
      final directory = await getApplicationDocumentsDirectory();
      final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final file = File('${directory.path}/timeanchor_export_$timestamp.csv');
      // 必须写 UTF-8 BOM：不加的话 Windows 版 Excel 打开中文列名会整列乱码，
      // 而这份 CSV 的主要用途就是「用 Excel 打开看一眼」。
      await file.writeAsString('\uFEFF$csv');

      // 关闭加载对话框（只关这一次，下面分享失败不能再 pop，否则会把整个导出页弹掉）
      if (context.mounted) Navigator.pop(context);

      // 分享文件。单独 try：分享失败只提示，不影响已经写好的文件
      if (context.mounted) {
        try {
          await Share.shareXFiles(
            [XFile(file.path)],
            subject: '时光锚数据导出 - CSV格式',
          );
        } catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('分享失败，文件已保存到：${file.path}')),
            );
          }
        }
      }
    } catch (e) {
      // 关闭加载对话框
      if (context.mounted) Navigator.pop(context);

      // 显示错误提示
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('导出失败: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// 导出为 JSON 格式
  Future<void> _exportJSON(
      BuildContext context, WidgetRef ref, ThemeData theme) async {
    try {
      final db = ref.read(databaseProvider);

      // 显示加载对话框
      if (!context.mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => Center(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(
                    '正在导出...',
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 获取所有数据
      final records = await db.getAllRecords();
      final goals = await db.getAllGoals();
      final labels = await db.getAllLabels();
      final labelMap = await db.getRecordLabelsMap();

      // 生成 JSON 内容
      final json = {
        'exportTime': DateTime.now().toIso8601String(),
        'version': AppInfo.version,
        'data': {
          'records': records.map((r) {
            final recordLabels = labelMap[r.id] ?? const <RecordLabelInfo>[];
            final category =
                (r.appCategory.isEmpty || r.appCategory == AppCategory.other)
                    ? AppCategory.classify(r.packageName)
                    : r.appCategory;
            return {
              'id': r.id,
              'appName': r.appName,
              'packageName': r.packageName,
              'appCategory': category,
              'appCategoryLabel': AppCategory.labelOf(category),
              'track': r.goalId == null ? 'usage_stats' : 'goal_monitor',
              'goalId': r.goalId,
              'startTime': DateTime.fromMillisecondsSinceEpoch(r.startTime)
                  .toIso8601String(),
              'endTime': DateTime.fromMillisecondsSinceEpoch(r.endTime)
                  .toIso8601String(),
              'duration': r.duration,
              'date': r.date.toIso8601String(),
              'launchCount': r.launchCount,
              'labels': recordLabels.map((l) => l.name).toList(),
              'isEffective': recordLabels.isEmpty
                  ? null
                  : recordLabels.any((l) => l.isEffective),
            };
          }).toList(),
          'goals': goals
              .map((g) => {
                    'id': g.id,
                    'title': g.title,
                    'description': g.description,
                    'plannedDuration': g.plannedDuration,
                    'actualDuration': g.actualDuration,
                    'status': g.status,
                    'completed': g.completed,
                    'userNote': g.userNote,
                    'aiReviewText': g.aiReviewText,
                    'aiReviewFeedback': g.aiReviewFeedback,
                    'startTime':
                        DateTime.fromMillisecondsSinceEpoch(g.startTime)
                            .toIso8601String(),
                    'endTime': g.endTime != null
                        ? DateTime.fromMillisecondsSinceEpoch(g.endTime!)
                            .toIso8601String()
                        : null,
                    'createdAt': g.createdAt.toIso8601String(),
                  })
              .toList(),
          'labels': labels
              .map((l) => {
                    'id': l.id,
                    'name': l.name,
                    'emoji': l.emoji,
                    'color': l.color,
                    'isPreset': l.isPreset,
                    'isEffective': l.isEffective,
                  })
              .toList(),
        },
      };

      // 转换为 JSON 字符串
      final jsonString = const JsonEncoder.withIndent('  ').convert(json);

      // 保存文件
      final directory = await getApplicationDocumentsDirectory();
      final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final file = File('${directory.path}/timeanchor_export_$timestamp.json');
      await file.writeAsString(jsonString);

      // 关闭加载对话框（只关这一次）
      if (context.mounted) Navigator.pop(context);

      // 分享文件。单独 try：分享失败只提示，不影响已经写好的文件，
      // 更不能因为 catch 里再 pop 一次而把整个导出页弹掉。
      if (context.mounted) {
        try {
          await Share.shareXFiles(
            [XFile(file.path)],
            subject: '时光锚数据导出 - JSON格式',
          );
        } catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('分享失败，文件已保存到：${file.path}')),
            );
          }
        }
      }
    } catch (e) {
      // 关闭加载对话框
      if (context.mounted) Navigator.pop(context);

      // 显示错误提示
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('导出失败: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }
}

/// 导出选项卡片
class _ExportOption extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final Color color;
  final VoidCallback onTap;

  const _ExportOption({
    required this.icon,
    required this.title,
    required this.description,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: color),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.3),
            ),
          ],
        ),
      ),
    );
  }
}
