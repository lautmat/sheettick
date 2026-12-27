import 'package:drift/drift.dart';

import '../db/database.dart';
import 'daily_alert.dart';
import 'reminder_planner.dart';
import 'reminder_scheduler.dart';
import 'snooze.dart';

/// How far back a reminder still counts when the app was closed or asleep, and how far ahead it is planned.
const kReminderLookBack = Duration(hours: 24);
const kReminderLookAhead = Duration(days: 90);

/// Everything the device should notify about, earliest first: the reminders of the tasks and, when [dailyAlert] is on,
/// the daily alerts. They are one plan because the scheduler cancels whatever is not in it.
List<PlannedReminder> planNotifications(
  List<Task> tasks, {
  required DateTime now,
  required String? zone,
  Map<String, Snooze> snoozes = const {},
  DailyAlertSetting dailyAlert = const DailyAlertSetting(),
  Set<String> hiddenListIds = const {},
}) {
  final plan = [
    ...planReminders(
      tasks,
      after: now.subtract(kReminderLookBack),
      until: now.add(kReminderLookAhead),
      deviceZone: zone,
      snoozes: snoozes,
    ),
    ...planDailyAlerts(tasks, dailyAlert, now: now, deviceZone: zone, hiddenListIds: hiddenListIds),
    ...planPriorityCheckInAlerts(tasks, now: now, deviceZone: zone, hiddenListIds: hiddenListIds),
  ];
  return plan..sort((a, b) => a.at.compareTo(b.at));
}

/// Plans the reminders of every task in [db] (with the snoozes recorded there) and hands the plan to [scheduler], which
/// replaces what it had. For callers with no running UI to watch the tasks, such as the background sync
/// (`docs/sync-protocol.md`, step 6). [zone] is the IANA name of the device's zone, or null when it is not known.
Future<void> replanReminders({
  required AppDatabase db,
  required ReminderScheduler scheduler,
  required String? zone,
  required DateTime now,
}) async {
  final tasks = await db.select(db.tasks).get();
  final snoozes = await snoozeStoreOf(db).load();
  final hidden = await (db.select(db.lists)..where((l) => l.deleted.equals(true) | l.archived.equals(true))).get();
  final plan = planNotifications(
    tasks,
    now: now,
    zone: zone,
    snoozes: snoozes,
    dailyAlert: await loadDailyAlert(db),
    hiddenListIds: {for (final l in hidden) l.id},
  );
  await scheduler.replaceAll(plan, now);
}
