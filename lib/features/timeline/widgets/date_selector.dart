import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_theme.dart';
import 'month_calendar_sheet.dart';

class DateSelector extends StatefulWidget {
  final DateTime selectedDate;
  final ValueChanged<DateTime> onDateChanged;

  const DateSelector({
    super.key,
    required this.selectedDate,
    required this.onDateChanged,
  });

  @override
  State<DateSelector> createState() => _DateSelectorState();
}

class _DateSelectorState extends State<DateSelector> {
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    // 延迟滚动到最后一个位置（最新日期）。
    // 必须判 hasClients：首帧视口可能还没 attach，
    // 直接 jumpTo 会抛 "ScrollController not attached"。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final today = DateTime.now();

    // 生成最近14天
    final recent = List.generate(14, (i) {
      return DateTime(today.year, today.month, today.day - (13 - i));
    });

    // 选中日不在最近 14 天里（用户从月历翻到了更早的某天）时，把它插到
    // 最前面。否则横向条上没有任何一格是高亮的，用户看不出"现在看的是
    // 哪一天"，也点不回去——之前只能再开一次月历重选。
    final selectedDay = DateTime(
      widget.selectedDate.year,
      widget.selectedDate.month,
      widget.selectedDate.day,
    );
    final selectedInRecent = recent.any((d) => _isSameDay(d, selectedDay));
    final dates = selectedInRecent ? recent : [selectedDay, ...recent];

    return SizedBox(
      // 72 → 64：把省下来的高度让给下面的时间轴
      height:
          MediaQuery.textScalerOf(context).scale(43).clamp(54.0, 110.0) + 10,
      child: ListView.builder(
        controller: _scrollController,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: dates.length + 1, // +1 for date picker button
        itemBuilder: (context, index) {
          if (index == dates.length) {
            // 最后一项：日期选择器按钮
            return Padding(
              padding: const EdgeInsets.only(left: 6),
              child: _MoreDateButton(
                onTap: () => _showDatePicker(context),
              ),
            );
          }
          final date = dates[index];
          final isSelected = _isSameDay(date, widget.selectedDate);
          final isToday = _isSameDay(date, today);

          return Padding(
            padding: const EdgeInsets.only(right: 6),
            child: GestureDetector(
              onTap: () => widget.onDateChanged(date),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 48,
                decoration: BoxDecoration(
                  color: isSelected
                      ? theme.colorScheme.primary
                      : theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isSelected
                        ? Colors.transparent
                        : theme.colorScheme.onSurface.withValues(alpha: 0.08),
                  ),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: theme.colorScheme.primary
                                .withValues(alpha: 0.3),
                            blurRadius: 8,
                            offset: const Offset(0, 4),
                          )
                        ]
                      : null,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      DateFormat('E', 'zh_CN').format(date),
                      style: TextStyle(
                        fontSize: 11,
                        color: isSelected
                            ? Colors.white.withValues(alpha: 0.8)
                            : theme.colorScheme.onSurface
                                .withValues(alpha: 0.5),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${date.day}',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: isSelected
                            ? Colors.white
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                    if (isToday)
                      Container(
                        width: 4,
                        height: 4,
                        margin: const EdgeInsets.only(top: 2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isSelected
                              ? Colors.white
                              : theme.colorScheme.primary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  void _showDatePicker(BuildContext context) async {
    // 原来是 showDatePicker：一块跟 App 配色无关的灰面板，也看不出哪天有
    // 记录。换成自绘月历（见 MonthCalendarSheet）。
    final picked = await MonthCalendarSheet.show(
      context,
      selectedDate: widget.selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (!mounted || picked == null) return;
    widget.onDateChanged(picked);
    // 月历可以选中屏幕外的日期，横条要跟随滚到对应的日子。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final now = DateTime.now();
      final daysAgo = DateTime.utc(now.year, now.month, now.day)
          .difference(DateTime.utc(picked.year, picked.month, picked.day))
          .inDays;
      final index = (13 - daysAgo).clamp(0, 13);
      final position = _scrollController.position;
      final offset = (20 + 54 * index + 24 - position.viewportDimension / 2)
          .clamp(0.0, position.maxScrollExtent);
      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollController.jumpTo(offset);
      } else {
        _scrollController.animateTo(offset,
            duration: const Duration(milliseconds: 230), curve: Curves.easeOut);
      }
    });
  }
}

class _MoreDateButton extends StatelessWidget {
  final VoidCallback onTap;
  const _MoreDateButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 52,
        decoration: BoxDecoration(
          color: theme.brightness == Brightness.dark
              ? AppTheme.darkSurfaceHigh
              : theme.colorScheme.primary.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: theme.colorScheme.primary.withValues(alpha: 0.22),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.calendar_month_rounded,
              size: 19,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 3),
            Text(
              '选日期',
              style: TextStyle(
                fontSize: 9.5,
                height: 1.1,
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
