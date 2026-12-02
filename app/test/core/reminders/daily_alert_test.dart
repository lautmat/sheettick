import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/reminders/alarm_reminder_scheduler.dart';
import 'package:sheettick/core/reminders/daily_alert.dart';
import 'package:sheettick/core/reminders/reminder_planner.dart';
import 'package:sheettick/core/reminders/reminder_trigger.dart';
import 'package:sheettick/core/reminders/replan.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/task_status.dart';

import 'reminder_scheduler_test.dart' show FakeAlarms;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late LocalWriter writer;
  const paris = 'Europe/Paris';
  const on = DailyAlertSetting(enabled: true);
  // 07:00 in Paris on Saturday 7 November 2026.
  final now = DateTime.utc(2026, 11, 7, 6);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    writer = LocalWriter(DriftLocalStore(db), deviceId: 'and-test');
  });

  tearDown(() => db.close());

  Future<String> add(String title, String? due, [Map<String, Object?> more = const {}]) => writer.insert('tasks', {
    'title': title,
    if (due != null) ...{'due_at': due, 'all_day': true},
    ...more,
  });

  Future<List<PlannedDailyAlert>> alerts({
    DailyAlertSetting setting = on,
    DateTime? at,
    Set<String> hidden = const {},
    int days = 3,
  }) async => planDailyAlerts(
    await db.select(db.tasks).get(),
    setting,
    now: at ?? now,
    deviceZone: paris,
    hiddenListIds: hidden,
    days: days,
  );

  group('the setting', () {
    test('is off at 08:00 until it is stored, and survives a round trip', () async {
      expect(await loadDailyAlert(db), const DailyAlertSetting());
      expect((await loadDailyAlert(db)).enabled, isFalse);
      expect((await loadDailyAlert(db)).time, '08:00');
      const chosen = DailyAlertSetting(enabled: true, hour: 7, minute: 5);
      await saveDailyAlert(db, chosen);
      expect(await loadDailyAlert(db), chosen);
    });

    test('text that is not a setting reads as the default', () {
      for (final text in ['', 'yes', 'on|24:00', 'on|08:60', 'on|8:00']) {
        expect(DailyAlertSetting.parse(text), const DailyAlertSetting(), reason: text);
      }
    });
  });

  group('planDailyAlerts', () {
    test('nothing when it is off', () async {
      await add('Pay rent', '2026-11-07');
      expect(await alerts(setting: const DailyAlertSetting()), isEmpty);
    });

    test('says what is due today and overdue on each coming day, today\'s named first', () async {
      await add('Pay rent', '2026-11-07');
      await add('Old one', '2026-11-05');
      await add('Tomorrow one', '2026-11-08');
      final plan = await alerts();
      expect(plan.map((a) => a.day), ['2026-11-07', '2026-11-08', '2026-11-09']);
      expect(plan[0].title, '1 task due today, 1 overdue');
      expect(plan[0].body, 'Pay rent\nOld one');
      expect(plan[0].at, DateTime.utc(2026, 11, 7, 7)); // 08:00 in Paris
      expect(plan[1].title, '1 task due today, 2 overdue');
      expect(plan[1].body, 'Tomorrow one\nOld one\nPay rent');
      expect(plan[2].title, '3 tasks overdue');
    });

    test('a day with nothing due has no alert', () async {
      await add('Later', '2026-11-09');
      await add('No date', null);
      expect((await alerts()).map((a) => a.day), ['2026-11-09']);
    });

    test('leaves out finished and deleted tasks and those of hidden lists', () async {
      await add('Done', '2026-11-07', {'status': TaskStatus.completed.value});
      final gone = await add('Gone', '2026-11-07');
      await writer.update('tasks', gone, {'deleted': true});
      await add('Archived', '2026-11-07', {'list_id': 'old'});
      expect(await alerts(hidden: {'old'}), isEmpty);
    });

    test('names the first five, the higher priority first, then counts the rest', () async {
      for (var i = 1; i <= 7; i++) {
        await add('Task $i', '2026-11-07', {'sort_order': i * 1.0, 'priority': i == 7 ? 5 : 0});
      }
      final first = (await alerts(days: 1)).single;
      expect(first.title, '7 tasks due today');
      expect(first.body, 'Task 7\nTask 1\nTask 2\nTask 3\nTask 4\nand 2 more');
    });

    test('keeps today\'s alert after its time, for a platform that catches up, but never an earlier day', () async {
      await add('Old one', '2026-11-01');
      final plan = await alerts(at: DateTime.utc(2026, 11, 7, 15), days: 2);
      expect(plan.map((a) => a.day), ['2026-11-07', '2026-11-08']);
    });

    test('keeps the clock time when the clocks change', () async {
      await add('Spring', '2027-03-27');
      final plan = await alerts(at: DateTime.utc(2027, 3, 27, 5), days: 2);
      expect(plan.map((a) => a.at), [DateTime.utc(2027, 3, 27, 7), DateTime.utc(2027, 3, 28, 6)]);
    });

    test('has its own key and id for each day, and no task buttons', () async {
      await add('Old one', '2026-11-01');
      final plan = await alerts(days: 2);
      expect(plan.map((a) => a.key), ['daily-alert|2026-11-07', 'daily-alert|2026-11-08']);
      expect(plan[0].notificationId, isNot(plan[1].notificationId));
      expect(plan.every((a) => !a.hasTaskActions), isTrue);
    });
  });

  group('in the one notification plan', () {
    test('comes with the reminders, and replanning from the database keeps both', () async {
      await add('Pay rent', '2026-11-07', {'reminders': '["TRIGGER:PT9H"]'});
      await saveDailyAlert(db, on);
      final alarms = FakeAlarms();
      await replanReminders(db: db, scheduler: AlarmReminderScheduler(alarms), zone: paris, now: now);
      // The reminder, and an alert for each of the days ahead.
      expect(alarms.pending, hasLength(1 + kDailyAlertDays));
      expect(alarms.actions.values.where((a) => a), hasLength(1));

      // Turned off, a new run of the scheduler cancels every alert and keeps the reminder.
      await saveDailyAlert(db, const DailyAlertSetting());
      await replanReminders(db: db, scheduler: AlarmReminderScheduler(alarms), zone: paris, now: now);
      expect(alarms.pending, hasLength(1));
    });

    test('replanning leaves out the tasks of an archived list', () async {
      final list = await writer.insert('lists', {'name': 'Old', 'archived': true});
      await add('Hidden', '2026-11-07', {'list_id': list});
      await saveDailyAlert(db, on);
      final alarms = FakeAlarms();
      await replanReminders(db: db, scheduler: AlarmReminderScheduler(alarms), zone: paris, now: now);
      expect(alarms.pending, isEmpty);
    });

    test('is in time order', () async {
      await add('Pay rent', '2026-11-07', {'reminders': '["TRIGGER:PT7H30M"]'});
      final plan = planNotifications(await db.select(db.tasks).get(), now: now, zone: paris, dailyAlert: on);
      expect(plan.first, isNot(isA<PlannedDailyAlert>()));
      expect(plan[1], isA<PlannedDailyAlert>());
      expect(plan.map((r) => r.at).toList(), [...plan.map((r) => r.at)]..sort());
    });
  });

  test('a task reminder keeps its buttons', () {
    expect(
      PlannedReminder(taskId: 'a', trigger: const ReminderTrigger(), at: now, title: 't', body: 'b').hasTaskActions,
      isTrue,
    );
  });
}
