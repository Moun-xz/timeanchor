import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../core/database/app_database.dart';
import '../../core/theme/app_theme.dart';
import '../../core/services/accessibility_service.dart';
import '../../core/services/usage_stats_service.dart';
import '../../core/utils/time_formatter.dart';
import '../../core/widgets/page_header.dart';
import '../stats/stats_page.dart';
import 'goal_report_page.dart';
import 'distraction_heatmap_page.dart';
import 'goal_stats_trend_page.dart';
import 'widgets/permission_status_banner.dart';

/// 目标管理页面
class GoalTrackingPage extends ConsumerStatefulWidget {
  const GoalTrackingPage({super.key});

  @override
  ConsumerState<GoalTrackingPage> createState() => _GoalTrackingPageState();
}

class _GoalTrackingPageState extends ConsumerState<GoalTrackingPage>
    with WidgetsBindingObserver {
  // 进程内防重复弹窗：同一次运行中只弹一次
  // 注意：从后台回来不重置，因为用户已知情（去设置也是自愿的）
  // 只在 App 冷启动时检测并弹一次；如果用户已开启权限则检测到 true 不会弹
  static bool _dialogShown = false;
  Timer? _permissionCheck;
  Timer? _startupRetry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 启动时检测：500ms 后第一次，3s 后补充一次（等服务初始化完成）
    _permissionCheck =
        Timer(const Duration(milliseconds: 500), _checkPermission);
    _startupRetry = Timer(const Duration(seconds: 3), _checkPermission);
  }

  @override
  void dispose() {
    _permissionCheck?.cancel();
    _startupRetry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// App 从后台回来：只有在权限已开启状态下才重置标志（允许再次检测）
  /// 如果权限没开，从后台回来不重新弹（避免无限弹窗）
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 不重置 _dialogShown，防止无限弹窗
      // 只做一次检测：如果权限开了就什么都不做，如果没开且还没弹过才弹
      _permissionCheck?.cancel();
      _permissionCheck =
          Timer(const Duration(milliseconds: 500), _checkPermission);
    }
  }

  Future<void> _checkPermission() async {
    if (!mounted || _dialogShown) return;
    // 只检查「使用情况访问」这一项。
    //
    // 原来这里拦的是无障碍服务：没开就弹一个不可取消的对话框。但在
    // MIUI / HyperOS 上无障碍很容易被系统撤销，用户每次回来都被这个
    // 弹窗堵一次，而目标记录其实可以完全走 UsageStats 事件流完成。
    // 现在无障碍是可选增强，只有真正会导致「记不到任何数据」的
    // UsageStats 权限才值得在开始目标前拦一道。
    bool ok;
    try {
      ok = await ref.read(usageStatsServiceProvider).hasPermission();
    } catch (_) {
      ok = false;
    }
    if (!mounted ||
        ok ||
        _dialogShown ||
        ModalRoute.of(context)?.isCurrent != true) return; // 已开启，什么都不做
    _dialogShown = true;
    _showUsageStatsPrompt(context);
  }

  void _showUsageStatsPrompt(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('开启「使用情况访问」'),
          content: const Text(
            '时光锚需要这项权限才能读取系统的前台应用记录，用于统计目标期间的使用时长。\n\n'
            '它读取的是系统自己的使用统计，不涉及屏幕内容、聊天记录或输入内容。\n\n'
            '「无障碍服务」是可选的：不开也能正常记录，开了只是让记录更快落库。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('稍后再说'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.pop(context);
                await ref.read(usageStatsServiceProvider).requestPermission();
              },
              child: const Text('去开启'),
            ),
          ],
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final goalsAsync = ref.watch(allGoalsProvider);

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppPageHeader(
            title: '目标',
            subtitle: '设定目标，追踪专注',
            actions: [
              AppHeaderButton(
                icon: Icons.analytics_outlined,
                tooltip: '目标趋势',
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const GoalStatsTrendPage(),
                  ),
                ),
              ),
              AppHeaderButton(
                icon: Icons.local_fire_department_outlined,
                tooltip: '分心热力图',
                color: AppTheme.warningColor,
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const DistractionHeatmapPage(),
                  ),
                ),
              ),
              AppHeaderButton(
                icon: Icons.add_rounded,
                tooltip: '新建目标',
                filled: true,
                onPressed: () => _showCreateGoalDialog(context, ref),
              ),
            ],
          ),

          // 权限未开时常驻提示：原来只有一次性弹窗，点「暂不开启」后就彻底静默
          const PermissionStatusBanner(),

          // 目标列表
          Expanded(
            child: goalsAsync.when(
              data: (goals) => goals.isEmpty
                  ? _buildEmpty(context, theme)
                  : _buildGoalList(goals, theme, ref),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('加载失败: $e')),
            ),
          ),
        ],
      ),
    );
  }

  /// 空状态。
  /// 原来是一个居中的大图标 + 两行灰字，占满整屏却什么也没说；
  /// 现在改成「主行动卡 + 三步说明」，新用户第一眼就知道该点哪里。
  Widget _buildEmpty(BuildContext context, ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
      children: [
        _buildHeroCard(context, theme),
        const SizedBox(height: 22),
        Text(
          '它会怎么工作',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        _buildStep(
          theme,
          index: '01',
          title: '设定一段目标',
          desc: '给出时长和意图，例如「写代码 2 小时」',
        ),
        const SizedBox(height: 8),
        _buildStep(
          theme,
          index: '02',
          title: '自动记录切换',
          desc: '这段时间里每次切到别的 App，都会被记下时刻',
        ),
        const SizedBox(height: 8),
        _buildStep(
          theme,
          index: '03',
          title: '结束后看复盘',
          desc: '分心发生在第几分钟、被哪个 App 带走，一目了然',
        ),
      ],
    );
  }

  Widget _buildHeroCard(BuildContext context, ThemeData theme) {
    return Container(
      decoration: BoxDecoration(
        gradient: AppTheme.heroGradient,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        boxShadow: [
          BoxShadow(
            color: AppTheme.primaryColor.withValues(alpha: 0.35),
            blurRadius: 26,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            ),
            child:
                const Icon(Icons.flag_rounded, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 18),
          const Text(
            '开始一段专注',
            style: TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '设定时长，这段时间里每一次应用切换都会被记下来，结束后给你一份只针对这段时间的复盘。',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.82),
              fontSize: 13,
              height: 1.65,
            ),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () => _showCreateGoalDialog(context, ref),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: AppTheme.primaryDeep,
              ),
              child: const Text('创建第一个目标'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStep(
    ThemeData theme, {
    required String index,
    required String title,
    required String desc,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            index,
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppTheme.primaryColor,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  desc,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGoalList(List<Goal> goals, ThemeData theme, WidgetRef ref) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
      itemCount: goals.length,
      itemBuilder: (context, index) {
        final goal = goals[index];
        return _GoalCard(
          key: ValueKey(goal.id),
          goal: goal,
          onRepeat: () => _showCreateGoalDialog(context, ref, previous: goal),
        );
      },
    );
  }

  /// 已有进行中的目标时，问一下要不要先结束它。
  /// 不处理的话可以同时存在多个 active 目标，旧的永远结束不了、
  /// 计时器一直跳，也再收不到任何记录。
  Future<bool> _confirmReplaceActive(BuildContext context, Goal active) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('还有进行中的目标'),
        content: Text('「${active.title}」还没结束。\n\n要先结束它，再开始新的目标吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('结束并开始'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  void _showCreateGoalDialog(BuildContext context, WidgetRef ref,
      {Goal? previous}) {
    final titleController = TextEditingController(text: previous?.title);
    final minutes = previous?.plannedDuration ?? 30;
    final durationController =
        TextEditingController(text: minutes > 0 ? '$minutes' : '30');
    bool isCountdownMode = minutes > 0;
    String? errorMsg;
    bool submitting = false;

    final route = DialogRoute<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final theme = Theme.of(dialogContext);
          return PopScope(
              canPop: !submitting,
              child: AlertDialog(
                title: Text(previous == null ? '创建目标' : '再次开始'),
                // 键盘弹起 + 两个输入框 + 分段按钮，小屏会顶破内容区
                scrollable: true,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: titleController,
                      textInputAction: TextInputAction.next,
                      onChanged: (_) {
                        if (errorMsg != null)
                          setDialogState(() => errorMsg = null);
                      },
                      decoration: const InputDecoration(
                        labelText: '目标标题',
                        hintText: '例如：写代码2小时',
                      ),
                    ),
                    const SizedBox(height: 16),

                    // 模式切换
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: true,
                          label: Text('倒计时'),
                          icon: Icon(Icons.timer_outlined),
                        ),
                        ButtonSegment(
                          value: false,
                          label: Text('自由计时'),
                          icon: Icon(Icons.all_inclusive),
                        ),
                      ],
                      selected: {isCountdownMode},
                      onSelectionChanged: (Set<bool> selected) {
                        setDialogState(() {
                          errorMsg = null;
                          isCountdownMode = selected.first;
                        });
                      },
                    ),
                    const SizedBox(height: 16),

                    // 根据模式显示不同的输入框
                    if (isCountdownMode) ...[
                      TextField(
                        controller: durationController,
                        onChanged: (_) => setDialogState(() => errorMsg = null),
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: '预计时长（分钟）',
                          suffixText: '分钟',
                          helperText: '设定固定时长，到时自动提醒',
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final minutes in [15, 25, 45, 60])
                            ChoiceChip(
                              label: Text('$minutes 分钟',
                                  style: theme.textTheme.labelLarge),
                              showCheckmark: false,
                              selected: durationController.text == '$minutes',
                              onSelected: submitting
                                  ? null
                                  : (_) {
                                      FocusScope.of(dialogContext).unfocus();
                                      setDialogState(() {
                                        durationController.text = '$minutes';
                                        errorMsg = null;
                                      });
                                    },
                            ),
                        ],
                      ),
                    ] else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '自由计时模式',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '没有固定时长，手动开始/结束',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.6),
                            ),
                          ),
                        ],
                      ),
                    // 校验失败就地提示，不再用 SnackBar（会被弹窗遮住）
                    if (errorMsg != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: 15,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              errorMsg!,
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: theme.colorScheme.error),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: submitting
                        ? null
                        : () {
                            Navigator.pop(dialogContext);
                          },
                    child: Text('取消', style: theme.textTheme.labelLarge),
                  ),
                  FilledButton(
                    // 提交中禁用，避免连点建出两个同名目标
                    onPressed: submitting
                        ? null
                        : () async {
                            final title = titleController.text.trim();
                            if (title.isEmpty) {
                              setDialogState(() => errorMsg = '请输入目标标题');
                              return;
                            }

                            int? plannedDuration;
                            if (isCountdownMode) {
                              final parsed =
                                  int.tryParse(durationController.text.trim());
                              if (parsed == null) {
                                setDialogState(() => errorMsg = '预计时长请填数字');
                                return;
                              }
                              // 原来是 int.tryParse(...) ?? 30，输错静默变成 30；
                              // 填 0 或负数又会让下游把「倒计时」误判成「自由计时」
                              if (parsed < 1 || parsed > 480) {
                                setDialogState(
                                    () => errorMsg = '预计时长请填 1–480 分钟');
                                return;
                              }
                              plannedDuration = parsed;
                            }

                            setDialogState(() {
                              errorMsg = null;
                              submitting = true;
                            });

                            final db = ref.read(databaseProvider);
                            try {
                              final active = await db.getActiveGoal();
                              if (active != null) {
                                final replace = await _confirmReplaceActive(
                                  dialogContext,
                                  active,
                                );
                                if (!replace) {
                                  if (dialogContext.mounted) {
                                    setDialogState(() => submitting = false);
                                  }
                                  return;
                                }
                                // 用 cancelGoal 而不是 completeGoal(completed: false)：
                                // 被替换的目标是「被中止」，不是「跑完了但没完成」。
                                // completeGoal 会写 status='completed'，趋势统计把它
                                // 计入「完成 N 个」，完成率凭空多出水分；cancelled
                                // 状态由卡片渲染层正常显示，且不进任何完成口径。
                                await db.cancelGoal(active.id);
                                // 先解除服务对旧目标的指向，再创建新目标：
                                // 若 createGoal 失败，服务不会继续往已结束的
                                // 旧目标里写记录（否则报告会出现 endTime 之后的
                                // 记录，「息屏/其他」被算成负数）。
                                await AccessibilityService.setActiveGoal(null);
                              }

                              final goalId = await db.createGoal(
                                title: title,
                                plannedDuration: plannedDuration,
                              );

                              // 设置活跃的 goalId，开始监听 App 切换；
                              // 同时把目标信息带给前台服务，常驻通知上显示倒计时
                              await AccessibilityService.setActiveGoal(
                                goalId,
                                goalTitle: title,
                                plannedMinutes: plannedDuration,
                                startedTs:
                                    DateTime.now().millisecondsSinceEpoch,
                              );

                              // 列表和今日统计都要刷新，否则统计页「今日目标数」不动
                              ref.invalidate(allGoalsProvider);
                              ref.invalidate(todayGoalStatsProvider);

                              if (dialogContext.mounted)
                                Navigator.pop(dialogContext);
                            } catch (e) {
                              // 原来没有 try/catch：写库失败时对话框直接关掉、列表没变化，
                              // 用户完全不知道发生了什么
                              if (dialogContext.mounted) {
                                setDialogState(() {
                                  submitting = false;
                                  errorMsg = '创建失败：$e';
                                });
                              }
                            }
                          },
                    child: submitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text('开始',
                            style: theme.textTheme.labelLarge
                                ?.copyWith(color: theme.colorScheme.onPrimary)),
                  ),
                ],
              ));
        },
      ),
    );
    Navigator.of(context, rootNavigator: true).push(route);
    route.completed.whenComplete(() {
      titleController.dispose();
      durationController.dispose();
    });
  }
}

/// 目标卡片
class _GoalCard extends ConsumerStatefulWidget {
  final Goal goal;
  final VoidCallback onRepeat;
  const _GoalCard({super.key, required this.goal, required this.onRepeat});

  @override
  ConsumerState<_GoalCard> createState() => _GoalCardState();
}

class _GoalCardState extends ConsumerState<_GoalCard> {
  bool _isExpanded = false;
  Timer? _ticker;
  // 活跃目标：实时已过时间（秒）
  int _elapsedSeconds = 0;

  /// 活动记录的 future，缓存到 State 字段。
  /// 写在 build 里的话，每秒一次的计时 setState 都会产生新 Future，
  /// FutureBuilder 被当作新请求重置为加载态——展开时每秒闪一次
  /// 加载圈、每秒查一次库。
  Future<List<AppUsageRecord>>? _activityFuture;

  void _reloadActivity() {
    _activityFuture = ref
        .read(databaseProvider)
        .getRecordsByGoal(widget.goal.id)
        .then(_mergeRecords);
  }

  @override
  void initState() {
    super.initState();
    _startTickerIfActive();
  }

  @override
  void didUpdateWidget(_GoalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.goal.status != widget.goal.status) {
      _startTickerIfActive();
      // 目标结束时若正处于展开态，重查一次活动记录
      if (_isExpanded) _reloadActivity();
    }
  }

  void _startTickerIfActive() {
    _ticker?.cancel();
    if (widget.goal.status == 'active') {
      // 每次都按「当前时间 - 开始时间」重算，而不是每秒 ++。
      // 系统在后台会暂停/限制定时器，回到前台后自增的计数会少算整段后台时长，
      // 倒计时还停在一小时前。
      void recompute() {
        final startMs = widget.goal.startTime;
        _elapsedSeconds =
            ((DateTime.now().millisecondsSinceEpoch - startMs) / 1000)
                .round()
                .clamp(0, 999999);
      }

      recompute();
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(recompute);
        }
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// 把秒数格式化为 "2:05:33" 或 "12:07" 样式
  String _formatElapsed(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// 倒计时剩余秒数（负数表示超时）
  int _remainingSeconds() {
    final planned = widget.goal.plannedDuration; // 分钟
    if (planned <= 0) return 0;
    return planned * 60 - _elapsedSeconds;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    // 计算完成率（仅在有实际时长且是倒计时模式时显示）
    double? completionRate;
    Color progressColor;
    if (widget.goal.actualDuration != null && widget.goal.plannedDuration > 0) {
      completionRate =
          (widget.goal.actualDuration! / widget.goal.plannedDuration)
              .clamp(0, 1);
      if (completionRate >= 1) {
        progressColor = AppTheme.successInk(theme.brightness);
      } else if (completionRate >= 0.8) {
        progressColor = AppTheme.primaryColor;
      } else {
        progressColor = AppTheme.warningInk(theme.brightness);
      }
    } else {
      progressColor = theme.colorScheme.primary;
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: () {
          // 点击卡片跳转到目标报告页面
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => GoalReportPage(goal: widget.goal),
            ),
          );
        },
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 上半部分：标题和操作按钮
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: _getStatusColor(widget.goal.status, theme)
                        .withValues(alpha: 0.1),
                    child: Icon(
                      _getStatusIcon(widget.goal.status),
                      color: _getStatusColor(widget.goal.status, theme),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.goal.title,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        _buildTimeDisplay(widget.goal, theme),
                      ],
                    ),
                  ),
                  if (widget.goal.status == 'active')
                    IconButton(
                      icon: const Icon(Icons.stop_circle_outlined),
                      color: AppTheme.errorColor,
                      onPressed: () async {
                        await _endGoal(context, ref, widget.goal);
                      },
                      tooltip: '结束目标',
                    )
                  else
                    IconButton.filledTonal(
                      onPressed: widget.onRepeat,
                      icon: const Icon(Icons.replay_rounded, size: 21),
                      tooltip: '再次开始',
                    ),
                ],
              ),
              const SizedBox(height: 12),

              // 中间部分：时长信息
              if (widget.goal.status == 'active') ...[
                // ✅ 活跃状态：显示实时已过时间 + 倒计时（如有）
                Row(
                  children: [
                    // 已过时间（实时跳动）
                    Expanded(
                      child: Row(
                        children: [
                          Icon(Icons.timer_outlined,
                              size: 14, color: theme.colorScheme.primary),
                          const SizedBox(width: 4),
                          Text(
                            '已过 ${_formatElapsed(_elapsedSeconds)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // 倒计时（有 plannedDuration 时才显示）
                    if (widget.goal.plannedDuration > 0)
                      Builder(builder: (context) {
                        final rem = _remainingSeconds();
                        final isOvertime = rem < 0;
                        final displaySec = isOvertime ? -rem : rem;
                        return Row(
                          children: [
                            Icon(
                              isOvertime
                                  ? Icons.warning_amber_rounded
                                  : Icons.hourglass_bottom_rounded,
                              size: 14,
                              color: isOvertime
                                  ? AppTheme.errorColor
                                  : theme.colorScheme.onSurface
                                      .withValues(alpha: 0.5),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              isOvertime
                                  ? '超时 ${_formatElapsed(displaySec)}'
                                  : '剩 ${_formatElapsed(displaySec)}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: isOvertime
                                    ? AppTheme.errorColor
                                    : theme.colorScheme.onSurface
                                        .withValues(alpha: 0.5),
                                fontWeight: isOvertime ? FontWeight.w600 : null,
                              ),
                            ),
                          ],
                        );
                      }),
                  ],
                ),
              ] else ...[
                // ✅ 非活跃状态：显示静态时长摘要
                Row(
                  children: [
                    if (widget.goal.plannedDuration > 0)
                      Expanded(
                        child: Text(
                          '预计时长：${widget.goal.plannedDuration} 分钟',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    if (widget.goal.actualDuration != null)
                      Expanded(
                        child: Text(
                          '实际时长：${widget.goal.actualDuration} 分钟',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),

              // 底部部分：进度条（仅在倒计时模式且有实际时长时显示）
              if (completionRate != null)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: completionRate,
                        backgroundColor: progressColor.withValues(alpha: 0.2),
                        valueColor:
                            AlwaysStoppedAnimation<Color>(progressColor),
                        minHeight: 8,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '计划时长完成率：${(completionRate * 100).toStringAsFixed(0)}%',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: progressColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),

              // 展开按钮（仅活跃状态显示）
              if (widget.goal.status == 'active') ...[
                const SizedBox(height: 8),
                InkWell(
                  onTap: () {
                    setState(() {
                      _isExpanded = !_isExpanded;
                      if (_isExpanded) _reloadActivity();
                    });
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _isExpanded
                            ? Icons.keyboard_arrow_up
                            : Icons.keyboard_arrow_down,
                        size: 20,
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.5),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _isExpanded ? '收起活动记录' : '展开查看活动记录',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),

                // 展开后显示实时活动记录
                if (_isExpanded) ...[
                  const SizedBox(height: 12),
                  const Divider(),
                  const SizedBox(height: 12),
                  FutureBuilder<List<AppUsageRecord>>(
                    future: _activityFuture,
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) {
                        return const Center(
                            child: Padding(
                          padding: EdgeInsets.all(16),
                          child: CircularProgressIndicator(),
                        ));
                      }
                      // 展示时过滤掉不足 1 分钟的碎片（计入统计但不展示）
                      final records = snapshot.data!
                          .where((r) => r.duration >= 60000)
                          .toList();
                      if (records.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.all(16),
                          child: Center(
                            child: Text(
                              '暂无活动记录',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '活动记录（${records.length}条）',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          ...records.map((record) =>
                              _buildActivityRecord(context, record)),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActivityRecord(BuildContext context, AppUsageRecord record) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.apps,
            size: 18,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  record.appName,
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                Text(
                  '${record.startTime.formatTime()} - ${record.endTime.formatTime()}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
          Text(
            record.duration.formatDuration(),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  /// 根据目标状态构建时间显示文字
  Widget _buildTimeDisplay(Goal goal, ThemeData theme) {
    final startDt = DateTime.fromMillisecondsSinceEpoch(goal.startTime);
    final startStr = DateFormat('MM-dd HH:mm').format(startDt);

    String timeText;
    if (goal.status == 'active') {
      // 进行中：只显示开始时间
      timeText = '开始于 $startStr';
    } else if (goal.endTime != null) {
      // 已结束：显示 "开始 - 结束"
      final endDt = DateTime.fromMillisecondsSinceEpoch(goal.endTime!);
      final endStr = startDt.day == endDt.day
          ? DateFormat('HH:mm').format(endDt) // 同一天只显示时间
          : DateFormat('MM-dd HH:mm').format(endDt); // 跨天显示日期+时间
      timeText = '$startStr - $endStr';
    } else {
      // 无结束时间（理论上不应出现，兜底）
      timeText = startStr;
    }

    return Text(
      timeText,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
      ),
    );
  }

  Color _getStatusColor(String status, ThemeData theme) {
    switch (status) {
      case 'active':
        return theme.colorScheme.primary;
      case 'completed':
        return AppTheme.successColor;
      case 'cancelled':
        return Colors.grey;
      default:
        return Colors.grey;
    }
  }

  IconData _getStatusIcon(String status) {
    switch (status) {
      case 'active':
        return Icons.timer_outlined;
      case 'completed':
        return Icons.check_circle_outline;
      case 'cancelled':
        return Icons.cancel_outlined;
      default:
        return Icons.help_outline;
    }
  }

  /// ✅ 结束目标流程：询问完成度 -> 直接保存（活动标签在报告页单独打）
  Future<void> _endGoal(BuildContext context, WidgetRef ref, Goal goal) async {
    final completed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('结束目标'),
        content: Text('你认为完成了目标「${goal.title}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('没有'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('完成了'),
          ),
        ],
      ),
    );

    if (completed == null || !context.mounted) return; // 用户取消

    final db = ref.read(databaseProvider);
    await db.completeGoal(goal.id, completed: completed);
    await AccessibilityService.setActiveGoal(null);
    if (!context.mounted) return;
    ref.invalidate(allGoalsProvider);
    // ✅ 同步刷新统计页的目标统计数据（目标数、完成数、Top Apps）
    ref.invalidate(todayGoalStatsProvider);
    ref.invalidate(goalTopAppsProvider);
    ref.invalidate(completionRateTrendProvider);

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(completed ? '目标已完成' : '目标已结束'),
          action: SnackBarAction(
            label: '查看报告',
            onPressed: () async {
              final latest = await db.getGoalById(goal.id);
              if (context.mounted && latest != null) {
                Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => GoalReportPage(goal: latest)));
              }
            },
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }
}

/// 把同一个 App 相邻碎片合并为完整使用段（与报告页保持一致）
/// 阈值 130s = 2min 心跳 + 10s 容错
List<AppUsageRecord> _mergeRecords(List<AppUsageRecord> records,
    {int gapMs = 130000}) {
  if (records.isEmpty) return records;
  final sorted = [...records]
    ..sort((a, b) => a.startTime.compareTo(b.startTime));
  final merged = <AppUsageRecord>[];
  AppUsageRecord cur = sorted.first;
  for (int i = 1; i < sorted.length; i++) {
    final next = sorted[i];
    if (cur.packageName == next.packageName &&
        (next.startTime - cur.endTime) <= gapMs) {
      final newEnd = next.endTime > cur.endTime ? next.endTime : cur.endTime;
      cur =
          cur.copyWith(endTime: newEnd, duration: cur.duration + next.duration);
    } else {
      merged.add(cur);
      cur = next;
    }
  }
  merged.add(cur);
  return merged;
}

/// Provider（公开，以便其他页面（如设置页清除数据后）可以 invalidate）
final allGoalsProvider = FutureProvider<List<Goal>>((ref) async {
  final db = ref.watch(databaseProvider);
  return db.getAllGoals();
});
