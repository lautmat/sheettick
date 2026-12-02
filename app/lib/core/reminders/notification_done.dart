import '../db/database.dart';
import '../sync/local_writer.dart';
import '../tasks/task_completion.dart';
import '../tasks/task_dates.dart';
import '../tasks/task_postpone.dart';
import '../tasks/task_status.dart';
import 'snooze.dart';

/// What the platform hands back when a notification's Done button is pressed.
const kDoneActionId = 'done';

/// What the platform hands back when a notification's Tomorrow button is pressed.
const kTomorrowActionId = 'tomorrow';

/// Whether [actionId] is a button that changes the task itself, as opposed to a snooze, which stays on the device.
bool changesTask(String? actionId) => actionId == kDoneActionId || actionId == kTomorrowActionId;

/// Handles a press on a reminder notification's Done or Tomorrow button and returns the id of the task it changed, or
/// null when it changed nothing (see [completeFromNotification] and [postponeFromNotification]).
Future<String?> actFromNotification({
  required String? actionId,
  required String? payload,
  required AppDatabase db,
  required LocalWriter writer,
  required DateTime now,
  required String? zone,
}) async =>
    await completeFromNotification(actionId: actionId, payload: payload, db: db, writer: writer, now: now, zone: zone) ??
    await postponeFromNotification(actionId: actionId, payload: payload, db: db, writer: writer, now: now, zone: zone);

/// Handles a press on a reminder notification's Tomorrow button: postpones the reminder's task to tomorrow as the app
/// does ([postponeTasks]) and returns its id. Returns null, writing nothing, when [actionId] is not Tomorrow, [payload]
/// is not one of ours, the task is gone, deleted or no longer open, or it is already dated tomorrow or later: a reminder
/// can come days ahead, and "Tomorrow" must not pull such a task earlier.
Future<String?> postponeFromNotification({
  required String? actionId,
  required String? payload,
  required AppDatabase db,
  required LocalWriter writer,
  required DateTime now,
  required String? zone,
}) async {
  if (actionId != kTomorrowActionId) return null;
  final task = await _openTaskOf(payload, db);
  if (task == null) return null;
  final dates = TaskDates.fromRow(
    startAt: task.startAt,
    dueAt: task.dueAt,
    allDay: task.allDay,
    tz: task.tz,
    deviceZone: zone,
  );
  final day = dates.due ?? dates.start;
  if (day != null && daysBetween(TaskDates(zone: zone).wallOf(now), day) > 0) return null;
  final changed = await postponeTasks(writer, [task], PostponeTarget.tomorrow, now: now, zone: zone);
  return changed == 0 ? null : task.id;
}

/// The open task a notification's [payload] is about, or null.
Future<Task?> _openTaskOf(String? payload, AppDatabase db) async {
  final reminder = ReminderPayload.decode(payload);
  if (reminder == null) return null;
  final task = await (db.select(db.tasks)..where((t) => t.id.equals(reminder.taskId))).getSingleOrNull();
  if (task == null || task.deleted || task.status != TaskStatus.open.value) return null;
  return task;
}

/// Handles a press on a reminder notification's Done button: completes the reminder's task as the app does, so a
/// repeating task carries on to its next round ([setTaskStatus]), and returns its id. Returns null when [actionId] is not
/// Done, [payload] is not one of ours, or the task is gone, deleted or no longer open (finished on another device), in
/// which case nothing is written.
///
/// Garmin and other watches show an Android notification's buttons, so this is also how a task is ticked off from a
/// reminder on the wrist. [zone] is the IANA name of the device's zone, as for [setTaskStatus].
Future<String?> completeFromNotification({
  required String? actionId,
  required String? payload,
  required AppDatabase db,
  required LocalWriter writer,
  required DateTime now,
  required String? zone,
}) async {
  if (actionId != kDoneActionId) return null;
  final task = await _openTaskOf(payload, db);
  if (task == null) return null;
  await setTaskStatus(writer, task, TaskStatus.completed, now: now, zone: zone);
  return task.id;
}
