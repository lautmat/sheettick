import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/reminders/daily_alert.dart';
import '../../core/reminders/replan.dart';
import '../../core/reminders/snooze.dart';
import '../smart/smart_providers.dart';

/// Every task row. Reminders are planned from the local database, so a task changed by this device, by a sync or by
/// hand in the Sheet all end up in the same plan (`docs/sync-protocol.md`, step 6).
final allTasksProvider = StreamProvider<List<Task>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return db.select(db.tasks).watch();
});

/// Counts the times something other than a task changed the plan: a reminder was snoozed, the daily alert was set, or
/// the app came back to the front (a snooze may have been made on the notification with the app closed). The plan is made again on each change.
class PlanRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final planRevisionProvider = NotifierProvider<PlanRevision, int>(PlanRevision.new);

/// How often the plan is made again with no change, so a reminder that came into the look-ahead window is planned.
const _refresh = Duration(hours: 1);

/// Keeps the platform's reminders in step with the tasks: plans them whenever a task changes and hands the plan to the
/// scheduler. Watched once, by the app.
final remindersBindingProvider = Provider<void>((ref) {
  final scheduler = ref.watch(reminderSchedulerProvider);

  var generation = 0;

  Future<void> apply() async {
    final tasks = ref.read(allTasksProvider).value;
    final zone = ref.read(deviceZoneProvider);
    final hidden = ref.read(hiddenListIdsProvider);
    // Not before the archived lists are known: Windows could show a missed daily alert that counts their tasks.
    if (tasks == null || zone.isLoading || hidden.isLoading) return;
    final mine = ++generation;
    // Read fresh each time: a snooze made on the notification with the app closed was written by another isolate.
    final db = ref.read(appDatabaseProvider);
    final snoozes = await snoozeStoreOf(db).load();
    final dailyAlert = await loadDailyAlert(db);
    // A newer plan started while this one waited: it has the later tasks, so this one is dropped.
    if (mine != generation) return;
    final now = DateTime.now();
    final plan = planNotifications(
      tasks,
      now: now,
      zone: zone.value,
      snoozes: snoozes,
      dailyAlert: dailyAlert,
      hiddenListIds: hidden.value ?? const {},
    );
    await scheduler.replaceAll(plan, now);
  }

  ref.listen(allTasksProvider, (_, _) => unawaited(apply()), fireImmediately: true);
  // Archiving a list takes its tasks out of the daily alert.
  ref.listen(hiddenListIdsProvider, (_, _) => unawaited(apply()));
  ref.listen(deviceZoneProvider, (_, _) => unawaited(apply()));
  ref.listen(planRevisionProvider, (_, _) => unawaited(apply()));
  final timer = Timer.periodic(_refresh, (_) => unawaited(apply()));
  ref.onDispose(timer.cancel);
});
