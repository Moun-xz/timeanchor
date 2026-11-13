import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/theme/app_theme.dart';

/// 月历选择弹窗。
///
/// 原来这里直接调 `showDatePicker`，弹出来的是 Material 默认日历：一块
/// 与 App 配色无关的浅灰面板、圆角 28 的胶囊日格、没有「哪天有记录」的
/// 任何线索。时间轴本身是按天看的页面，日历却只说「选一个日期」，用户
/// 得靠记忆去猜哪天开过目标。
///
/// 这里换成自绘的月历，和其余页面共用 [AppTheme] 的圆角与主色：
/// - 有使用记录的日期在数字下面点一个小圆点，翻到哪个月都能看出哪天空；
/// - 今天用描边标出，选中用主色实心，两种状态可以同时存在；
/// - 未来的日期置灰不可点，而不是点了弹回「不能选择未来」；
/// - 底部固定「回到今天」，翻远了不用一格一格翻回来。
class MonthCalendarSheet extends ConsumerStatefulWidget {
  const MonthCalendarSheet({
    super.key,
    required this.selectedDate,
    required this.firstDate,
    this.lastDate,
  });

  final DateTime selectedDate;

  /// 可选范围下界（含当月）
  final DateTime firstDate;

  /// 可选范围上界（含当月），为空表示不限制
  final DateTime? lastDate;

  /// 打开弹窗，返回用户选中的日期；直接关掉返回 null。
  static Future<DateTime?> show(
    BuildContext context, {
    required DateTime selectedDate,
    required DateTime firstDate,
    DateTime? lastDate,
  }) {
    return showModalBottomSheet<DateTime>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => MonthCalendarSheet(
        selectedDate: selectedDate,
        firstDate: firstDate,
        lastDate: lastDate,
      ),
    );
  }

  @override
  ConsumerState<MonthCalendarSheet> createState() => _MonthCalendarSheetState();
}

class _MonthCalendarSheetState extends ConsumerState<MonthCalendarSheet> {
  /// 当前显示的月份（恒为当月 1 号）
  late DateTime _month;
  DateTime? _picked;

  /// 有记录的日期集合，按「本地零点」归一化后存放
  Set<DateTime> _recordDates = const {};

  DateTime get _lastDate => widget.lastDate ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _picked = widget.selectedDate;
    _month = DateTime(widget.selectedDate.year, widget.selectedDate.month);
    _loadRecordDates();
  }

  /// 只拉「当月范围内有记录的日期」，不取明细。
  ///
  /// 用 group by date 让 SQLite 自己去重：一个月最多 31 行，比把整月记录
  /// 读回来再在 Dart 里做 set 便宜得多。
  Future<void> _loadRecordDates() async {
    if (!mounted) return;
    try {
      final db = ref.read(databaseProvider);
      final from = DateTime(_month.year, _month.month, 1);
      final to = DateTime(_month.year, _month.month + 1, 1);
      final days = await db.datesWithRecords(from: from, to: to);
      if (!mounted) return;
      setState(() => _recordDates = days);
    } catch (_) {
      // 小圆点只是辅助信息，查不到就当作没有，不影响选日期
      if (!mounted) return;
      setState(() => _recordDates = const {});
    }
  }

  bool get _canGoPrev {
    final prev = DateTime(_month.year, _month.month - 1);
    return !prev
        .isBefore(DateTime(widget.firstDate.year, widget.firstDate.month));
  }

  bool get _canGoNext {
    final next = DateTime(_month.year, _month.month + 1);
    final limit = DateTime(_lastDate.year, _lastDate.month);
    return !next.isAfter(limit);
  }

  void _shiftMonth(int delta) {
    final target = DateTime(_month.year, _month.month + delta);
    if (target
        .isBefore(DateTime(widget.firstDate.year, widget.firstDate.month))) {
      return;
    }
    if (target.isAfter(DateTime(_lastDate.year, _lastDate.month))) return;
    setState(() => _month = target);
    _loadRecordDates();
  }

  bool _isSelectable(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    final lo = DateTime(
        widget.firstDate.year, widget.firstDate.month, widget.firstDate.day);
    final hi = DateTime(_lastDate.year, _lastDate.month, _lastDate.day);
    return !d.isBefore(lo) && !d.isAfter(hi);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final today = DateTime.now();

    // 当月第一天是周几（周一为一周起始），再补上前置空格
    final firstOfMonth = DateTime(_month.year, _month.month, 1);
    final leading = (firstOfMonth.weekday - 1) % 7;
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    // 行数固定 6：切月份时高度不跳动，弹窗不会一跳一跳的
    final cellCount = 42;
    final cells = <DateTime?>[
      for (var i = 0; i < leading; i++) null,
      for (var d = 1; d <= daysInMonth; d++)
        DateTime(_month.year, _month.month, d),
      for (var i = leading + daysInMonth; i < cellCount; i++) null,
    ];

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppTheme.darkSurface : AppTheme.surfaceColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLg),
        ),
      ),
      child: SafeArea(
        top: false,
        // 高度上限固定为屏幕的 92%：内容本身是自适应高度，但小屏或系统
        // 字体放大时整块会超出弹窗可用空间，这时从中间滚动、底部的
        // 「确定」始终留在屏幕内，不会被顶出可视区。
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.92,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // ===== 顶部抓手 =====
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),

                // ===== 月份导航 =====
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_month.year} 年',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.45),
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${_month.month} 月',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              height: 1.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _NavButton(
                      icon: Icons.chevron_left_rounded,
                      enabled: _canGoPrev,
                      onTap: () => _shiftMonth(-1),
                    ),
                    const SizedBox(width: 6),
                    _NavButton(
                      icon: Icons.chevron_right_rounded,
                      enabled: _canGoNext,
                      onTap: () => _shiftMonth(1),
                    ),
                  ],
                ),

                const SizedBox(height: 14),

                // ===== 星期头 =====
                Row(
                  children: [
                    for (final label in const [
                      '一',
                      '二',
                      '三',
                      '四',
                      '五',
                      '六',
                      '日'
                    ])
                      Expanded(
                        child: Center(
                          child: Text(
                            label,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.4),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),

                const SizedBox(height: 6),

                // ===== 日期网格 =====
                // 宽度上限 360：格宽 = 容器宽 / 7，再按 1:1 定高。
                // 不设上限的话，平板/横屏下格宽会跟着屏宽一起放大，六行
                // 加起来能把弹窗顶出屏幕（800 宽时每格 109px、总共 650+）。
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      padding: EdgeInsets.zero,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 7,
                        childAspectRatio: 1,
                        mainAxisSpacing: 2,
                      ),
                      itemCount: cells.length,
                      itemBuilder: (context, index) {
                        final day = cells[index];
                        if (day == null) return const SizedBox.shrink();
                        final normalized =
                            DateTime(day.year, day.month, day.day);
                        return _DayCell(
                          day: day,
                          isToday: _isSameDay(day, today),
                          isSelected:
                              _picked != null && _isSameDay(day, _picked!),
                          hasRecords: _recordDates.contains(normalized),
                          enabled: _isSelectable(day),
                          primary: primary,
                          onTap: () => setState(() => _picked = day),
                        );
                      },
                    ),
                  ),
                ),

                const SizedBox(height: 6),

                // ===== 图例 + 操作 =====
                Row(
                  children: [
                    _LegendDot(primary: primary),
                    const SizedBox(width: 5),
                    Text(
                      '有记录',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.45),
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        final now =
                            DateTime(today.year, today.month, today.day);
                        setState(() {
                          _month = DateTime(now.year, now.month);
                          _picked = _isSelectable(now) ? now : _picked;
                        });
                        _loadRecordDates();
                      },
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        minimumSize: const Size(0, 34),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('回到今天', style: TextStyle(fontSize: 13)),
                    ),
                    const SizedBox(width: 4),
                    FilledButton(
                      onPressed: _picked == null
                          ? null
                          : () => Navigator.of(context).pop(_picked),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 38),
                        padding: const EdgeInsets.symmetric(horizontal: 22),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusSm),
                        ),
                      ),
                      child: const Text('确定', style: TextStyle(fontSize: 14)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = enabled
        ? theme.colorScheme.onSurface.withValues(alpha: 0.75)
        : theme.colorScheme.onSurface.withValues(alpha: 0.18);
    return GestureDetector(
      onTap: enabled ? onTap : null,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Icon(icon, size: 20, color: color),
      ),
    );
  }
}

/// 单个日格。三种状态可以叠加：今天（描边）、选中（实心）、有记录（圆点）。
class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.isToday,
    required this.isSelected,
    required this.hasRecords,
    required this.enabled,
    required this.primary,
    required this.onTap,
  });

  final DateTime day;
  final bool isToday;
  final bool isSelected;
  final bool hasRecords;
  final bool enabled;
  final Color primary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Color textColor;
    if (!enabled) {
      textColor = theme.colorScheme.onSurface.withValues(alpha: 0.18);
    } else if (isSelected) {
      textColor = Colors.white;
    } else if (isToday) {
      textColor = primary;
    } else {
      textColor = theme.colorScheme.onSurface.withValues(alpha: 0.88);
    }

    return GestureDetector(
      onTap: enabled ? onTap : null,
      behavior: HitTestBehavior.opaque,
      child: Center(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: isSelected ? primary : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: isToday && !isSelected
                ? Border.all(color: primary.withValues(alpha: 0.55), width: 1.4)
                : null,
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Text(
                '${day.day}',
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1,
                  fontWeight:
                      isSelected || isToday ? FontWeight.w700 : FontWeight.w500,
                  color: textColor,
                ),
              ),
              if (hasRecords && enabled)
                Positioned(
                  bottom: 5,
                  child: Container(
                    width: 3.5,
                    height: 3.5,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? Colors.white.withValues(alpha: 0.9)
                          : primary.withValues(alpha: 0.65),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.primary});
  final Color primary;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 3.5,
      height: 3.5,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: primary.withValues(alpha: 0.65),
      ),
    );
  }
}
