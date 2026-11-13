/// 自然日边界工具。
///
/// 数据库里的 `date` / `startTime` 边界必须用「左闭右开」：
/// `[dayStart, nextDayStart)`。之前用 `isBetweenValues(start, end)`（两端都包含），
/// 查询 10-20 日会把 10-21 日 00:00 的记录也带出来；更严重的是
/// `clearUsageStatsRecordsForDate(10-20)` 会把 10-21 日的记录一起删掉，
/// 于是「同步最近 7 天」每往旧一天走一步，就把前一天刚写好的数据删掉。
library;

/// 当天 00:00:00.000（本地时区）。
DateTime startOfDay(DateTime date) =>
    DateTime(date.year, date.month, date.day);

/// 次日 00:00:00.000（本地时区），作为当天范围的**开区间上界**。
///
/// 用 `DateTime(year, month, day + 1)` 而不是 `add(Duration(days: 1))`：
/// 后者固定加 24 小时，遇到夏令时切换会偏移一小时；日历日构造不会。
DateTime startOfNextDay(DateTime date) =>
    DateTime(date.year, date.month, date.day + 1);

/// 当天范围的结束时刻（开区间），语义上等于次日零点。
DateTime endOfDayExclusive(DateTime date) => startOfNextDay(date);

/// 是否落在 `[startOfDay(day), startOfNextDay(day))` 内。
bool isWithinDay(int timestampMs, DateTime day) {
  final start = startOfDay(day).millisecondsSinceEpoch;
  final end = startOfNextDay(day).millisecondsSinceEpoch;
  return timestampMs >= start && timestampMs < end;
}

/// 「一个月前」的零点，用于统计页的月视图。
///
/// 不能直接写 `DateTime(now.year, now.month - 1, now.day)`：Dart 会把
/// 溢出的日号进位——3 月 31 日会得到 3 月 3 日（而非 2 月 28 日），
/// 统计范围平白缩水近一周。这里把日号上限压到上个月的最后一天。
DateTime oneMonthAgo(DateTime now) {
  final lastDayOfPrevMonth = DateTime(now.year, now.month, 0).day;
  final day = now.day <= lastDayOfPrevMonth ? now.day : lastDayOfPrevMonth;
  return DateTime(now.year, now.month - 1, day);
}
