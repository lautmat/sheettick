import '../db/database.dart';
import '../tasks/priority.dart';
import '../tasks/smart_lists.dart';
import '../tasks/task_dates.dart';
import '../tasks/task_status.dart';
import 'reminder_planner.dart';
import 'reminder_trigger.dart';

/// This device's daily alert: one notification at [hour]:[minute] on the device clock that lists what is due that day.
/// It is kept in `device_state`, so it is never synced.
class DailyAlertSetting {
  const DailyAlertSetting({this.enabled = false, this.hour = 8, this.minute = 0});

  /// Reads the stored text (`on|08:00` or `off|08:00`). Anything else is the default: off, at 08:00.
  factory DailyAlertSetting.parse(String? text) {
    final m = RegExp(r'^(on|off)\|(\d{2}):(\d{2})$').firstMatch(text ?? '');
    if (m == null) return const DailyAlertSetting();
    final hour = int.parse(m.group(2)!), minute = int.parse(m.group(3)!);
    if (hour > 23 || minute > 59) return const DailyAlertSetting();
    return DailyAlertSetting(enabled: m.group(1) == 'on', hour: hour, minute: minute);
  }

  final bool enabled;
  final int hour;
  final int minute;

  /// The time as `HH:MM`.
  String get time => '${_two(hour)}:${_two(minute)}';

  String encode() => '${enabled ? 'on' : 'off'}|$time';

  DailyAlertSetting copyWith({bool? enabled, int? hour, int? minute}) =>
      DailyAlertSetting(enabled: enabled ?? this.enabled, hour: hour ?? this.hour, minute: minute ?? this.minute);

  @override
  bool operator ==(Object other) =>
      other is DailyAlertSetting && other.enabled == enabled && other.hour == hour && other.minute == minute;

  @override
  int get hashCode => Object.hash(enabled, hour, minute);

  @override
  String toString() => 'DailyAlertSetting(${encode()})';
}

Future<DailyAlertSetting> loadDailyAlert(AppDatabase db) async =>
    DailyAlertSetting.parse(await db.getDeviceState(DeviceStateKeys.dailyAlert));

Future<void> saveDailyAlert(AppDatabase db, DailyAlertSetting setting) =>
    db.setDeviceState(DeviceStateKeys.dailyAlert, setting.encode());

/// How many days of alerts are set ahead. Android shows them with the app closed, so they have to be there already.
const kDailyAlertDays = 30;

/// How many task names an alert lists before it says how many more there are.
const kDailyAlertNames = 5;

/// The daily alert for one day. It is about no single task, so it has no Done, Tomorrow or snooze buttons.
class PlannedDailyAlert extends PlannedReminder {
  PlannedDailyAlert({
    required this.day,
    required super.at,
    required super.title,
    required super.body,
    String? slot,
  }) : slot = slot ?? 'daily-alert',
       super(taskId: '', trigger: const ReminderTrigger());

  /// The calendar day the alert is for, as `YYYY-MM-DD`.
  final String day;

  /// Distinguishes multiple daily alerts on the same calendar day.
  final String slot;

  @override
  String get key => '$slot|$day';

  @override
  bool get hasTaskActions => false;
}

/// The daily alerts of today and the days after it, [days] in all, earliest first. Today's is included even when its
/// time has passed, so a platform that catches up on missed notifications can show it; earlier days never are. A day
/// with nothing due has no alert.
///
/// Each day is worked out from the tasks as they are now: what is due that day, and what will be overdue by then if
/// nothing changes. Every change to a task makes the plan again. The tasks counted are the ones the Today list shows:
/// open, not deleted, not in one of [hiddenListIds] (deleted or archived lists), dated that day or earlier.
List<PlannedDailyAlert> planDailyAlerts(
  Iterable<Task> tasks,
  DailyAlertSetting setting, {
  required DateTime now,
  String? deviceZone,
  Set<String> hiddenListIds = const {},
  int days = kDailyAlertDays,
}) {
  if (!setting.enabled) return const [];
  final zone = locationOf(deviceZone);
  final dated = <({Task task, DateTime day})>[];
  for (final task in tasks) {
    if (task.deleted || task.status != TaskStatus.open.value || hiddenListIds.contains(task.listId)) continue;
    final date = smartListDate(task, deviceZone);
    if (date != null) dated.add((task: task, day: dayOf(date)));
  }
  dated.sort((a, b) {
    final byDay = a.day.compareTo(b.day);
    if (byDay != 0) return byDay;
    final byPriority = b.task.priority.compareTo(a.task.priority);
    return byPriority != 0 ? byPriority : a.task.sortOrder.compareTo(b.task.sortOrder);
  });

  final today = dayOf(TaskDates(zone: deviceZone).wallOf(now));
  final alerts = <PlannedDailyAlert>[];
  for (var i = 0; i < days; i++) {
    final day = DateTime.utc(today.year, today.month, today.day + i);
    final dueToday = [for (final d in dated) if (d.day == day) d.task];
    final overdue = [for (final d in dated) if (d.day.isBefore(day)) d.task];
    if (dueToday.isEmpty && overdue.isEmpty) continue;
    // What is due today is named first: it is what the alert is for.
    final named = [...dueToday, ...overdue];
    final more = named.length - kDailyAlertNames;
    alerts.add(
      PlannedDailyAlert(
        day: '${day.year}-${_two(day.month)}-${_two(day.day)}',
        at: wallToInstant(DateTime.utc(day.year, day.month, day.day, setting.hour, setting.minute), zone),
        title: _headline(dueToday.length, overdue.length),
        body: [
          for (final t in named.take(kDailyAlertNames)) t.title.trim().isEmpty ? 'Untitled task' : t.title.trim(),
          if (more > 0) 'and $more more',
        ].join('\n'),
      ),
    );
  }
  return alerts;
}

/// The daily priority check-in reminders (always enabled):
/// - At 14:00 local time: still-pending high-priority tasks for the day (or overdue), with or without a due time.
/// - At 19:00 local time: still-pending high- and medium-priority tasks for the day (or overdue), with or without a due time.
List<PlannedDailyAlert> planPriorityCheckInAlerts(
  Iterable<Task> tasks, {
  required DateTime now,
  String? deviceZone,
  Set<String> hiddenListIds = const {},
  int days = kDailyAlertDays,
}) {
  final zone = locationOf(deviceZone);
  final dated = <({Task task, DateTime day})>[];
  for (final task in tasks) {
    if (task.deleted || task.status != TaskStatus.open.value || hiddenListIds.contains(task.listId)) continue;
    if (task.priority < Priority.medium.value) continue;
    final date = smartListDate(task, deviceZone);
    if (date != null) dated.add((task: task, day: dayOf(date)));
  }
  dated.sort((a, b) {
    final byPriority = b.task.priority.compareTo(a.task.priority);
    if (byPriority != 0) return byPriority;
    final byDay = a.day.compareTo(b.day);
    return byDay != 0 ? byDay : a.task.sortOrder.compareTo(b.task.sortOrder);
  });

  final today = dayOf(TaskDates(zone: deviceZone).wallOf(now));
  final alerts = <PlannedDailyAlert>[];
  final slots = [
    (hour: 14, minPriority: Priority.high.value, slot: 'priority-checkin-14'),
    (hour: 19, minPriority: Priority.medium.value, slot: 'priority-checkin-19'),
  ];
  for (var i = 0; i < days; i++) {
    final day = DateTime.utc(today.year, today.month, today.day + i);
    final dayKey = '${day.year}-${_two(day.month)}-${_two(day.day)}';
    for (final s in slots) {
      final matching = [
        for (final d in dated)
          if (!d.day.isAfter(day) && d.task.priority >= s.minPriority) d.task,
      ];
      if (matching.isEmpty) continue;
      final more = matching.length - kDailyAlertNames;
      final label = s.minPriority >= Priority.high.value ? 'high-priority' : 'high/medium-priority';
      final noun = matching.length == 1 ? 'task' : 'tasks';
      alerts.add(
        PlannedDailyAlert(
          day: dayKey,
          slot: s.slot,
          at: wallToInstant(DateTime.utc(day.year, day.month, day.day, s.hour), zone),
          title: '${matching.length} $label $noun pending',
          body: [
            for (final t in matching.take(kDailyAlertNames)) t.title.trim().isEmpty ? 'Untitled task' : t.title.trim(),
            if (more > 0) 'and $more more',
          ].join('\n'),
        ),
      );
    }
  }
  return alerts;
}

String _headline(int today, int overdue) {
  String tasks(int n) => n == 1 ? '1 task' : '$n tasks';
  if (overdue == 0) return '${tasks(today)} due today';
  if (today == 0) return '${tasks(overdue)} overdue';
  return '${tasks(today)} due today, $overdue overdue';
}

String _two(int n) => n.toString().padLeft(2, '0');
