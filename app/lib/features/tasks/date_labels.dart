import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/tasks/task_dates.dart';

/// The due of a task row, shown on [deviceZone].
extension TaskRowDates on Task {
  TaskDates dates(String? deviceZone) =>
      TaskDates.fromRow(dueAt: dueAt, allDay: allDay, tz: tz, deviceZone: deviceZone);
}

/// The time of day of [wall], in the device's 12 or 24 hour style.
String timeText(BuildContext context, DateTime wall) => MaterialLocalizations.of(context).formatTimeOfDay(
  TimeOfDay(hour: wall.hour, minute: wall.minute),
  alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
);

/// The day of [wall] as a list says it: Today, Tomorrow, Yesterday, then "Nov 12", with the year when it is not this
/// one. [today] is today's wall-clock reading.
String dayText(BuildContext context, DateTime wall, DateTime today) {
  final l10n = MaterialLocalizations.of(context);
  return switch (daysBetween(today, wall)) {
    0 => 'Today',
    1 => 'Tomorrow',
    -1 => 'Yesterday',
    _ => wall.year == today.year ? l10n.formatShortMonthDay(wall) : l10n.formatCompactDate(wall),
  };
}

/// One moment: its day, then its time when it has one ("Tomorrow, 9:00 AM"), with optional end time or duration.
String momentText(BuildContext context, DateTime wall, {required bool timed, required DateTime today, int? durationMin}) {
  final day = dayText(context, wall, today);
  if (!timed) return day;
  final start = '$day, ${timeText(context, wall)}';
  if (durationMin == null || durationMin <= 0) return start;
  final end = wall.add(Duration(minutes: durationMin));
  return daysBetween(wall, end) == 0 ? '$start–${timeText(context, end)}' : '$start (${formatDurationMin(durationMin)})';
}

/// What a list row says about a task's date: its due, as a day or as a moment.
String headlineText(BuildContext context, DateHeadline h, {int? durationMin}) =>
    momentText(context, h.wall, timed: h.timed, today: h.today, durationMin: durationMin);

/// What the dates chip on the task page says: the due, or "Add date" while there is none.
String datesSummary(
  BuildContext context,
  TaskDates dates,
  DateTime now, {
  int? durationMin,
  String? storedTz,
  bool showZone = false,
}) {
  final due = dates.due;
  if (due == null) return 'Add date';
  final text = momentText(context, due, timed: !dates.allDay, today: dates.wallOf(now), durationMin: durationMin);
  if (!showZone || dates.allDay) return text;
  final cleaned = cleanTimeZone(storedTz);
  if (cleaned == null) return dates.zone == null ? text : '$text · Floating';
  if (dates.zone != null && cleaned != dates.zone) return '$text · $cleaned';
  return text;
}
