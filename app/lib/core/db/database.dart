import 'dart:math';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import 'fts.dart';
import 'tables.dart';

part 'database.g.dart';

/// Keys of the `device_state` table.
abstract final class DeviceStateKeys {
  static const deviceId = 'device_id';
  static const spreadsheetId = 'spreadsheet_id';
  static const lastDriveModifiedTime = 'last_drive_modified_time';
  static const lastCompactionEpoch = 'last_compaction_epoch';
  static const lastSheetSchemaVersion = 'last_sheet_schema_version';

  /// When this device last checked which reminders were due (Windows shows reminders while the app runs).
  static const lastReminderLook = 'last_reminder_look';

  /// Prefix of the rows that hold reminders moved to a later time on this device, one row per reminder (see
  /// `core/reminders/snooze.dart`). Not synced.
  static const reminderSnoozePrefix = 'reminder_snooze:';

  /// Recent foreground and background sync runs and their errors on this device (see `core/sync/sync_log.dart`). Not synced.
  static const syncLog = 'sync_log';

  /// Recent sanitized release crash reports on this device (see `core/telemetry/crash_reporter.dart`). Not synced.
  static const crashLog = 'crash_log';

  /// Accent colour choice on this device (`blue`, `indigo`, etc.). Not synced.
  static const accentChoice = 'accent_choice';

  /// When the Android background sync last ran and how it went: `<UTC time>|<outcome name>` (see
  /// `core/sync/background_sync.dart`). Not synced. The app shows it so a silent job can be checked.
  static const lastBackgroundSync = 'last_background_sync';

  /// This device's daily alert: `on|HH:MM` or `off|HH:MM` (see `core/reminders/daily_alert.dart`). Not synced.
  static const dailyAlert = 'daily_alert';

  /// The theme picked on this device: `system`, `light` or `dark` (see `core/theme/theme_choice.dart`). Not synced.
  static const themeChoice = 'theme_choice';

  /// Defaults for new tasks on this device (date, priority, list; see `core/tasks/task_defaults.dart`). Not synced.
  static const taskDefaults = 'task_defaults';

  /// Whether the Completed tasks at the foot of a list are folded away: `true` or `false` (see
  /// `features/inbox/inbox_providers.dart`). Not synced.
  static const completedCollapsed = 'completed_collapsed';

  /// Prefix of the rows holding parent task ids whose subtasks are folded on this device (see
  /// `features/inbox/inbox_providers.dart`). Not synced.
  static const collapsedParentPrefix = 'collapsed_parent:';

  /// Sidebar width in pixels on wide desktop layouts. Not synced.
  static const sidebarWidth = 'sidebar_width';

  /// Task detail pane width in pixels on wide desktop layouts. Not synced.
  static const taskPaneWidth = 'task_pane_width';
}

/// Pragmas applied to every SQLite connection opened by [AppDatabase.open].
///
/// Android runs background sync and notification actions in separate Flutter engines that open the same database file
/// directly. `busy_timeout` comes before `journal_mode = WAL` so switching modes also waits instead of failing
/// immediately with `SQLITE_BUSY` (code 5) if another engine holds the file.
const kSqliteSetupPragmas = <String>[
  'PRAGMA busy_timeout = 5000;',
  'PRAGMA journal_mode = WAL;',
];

/// Local SQLite database. The UI reads and writes only this; the sync engine reconciles it with the Sheet.
///
/// Note: [schemaVersion] is the local SQLite migration version and is unrelated to the Sheet's
/// `meta.schema_version` (see `docs/sheet-schema.md`).
@DriftDatabase(tables: [Tasks, Lists, Folders, Sections, Checklist, Tags, Attachments, Meta, DeviceState])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  /// The on-device database file.
  factory AppDatabase.open() => AppDatabase(
    driftDatabase(
      name: 'sheettick',
      native: DriftNativeOptions(
        setup: (db) {
          for (final pragma in kSqliteSetupPragmas) {
            db.execute(pragma);
          }
        },
      ),
    ),
  );

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      for (final sql in [...ftsStatements, ...checklistFtsStatements]) {
        await customStatement(sql);
      }
    },
    // The FTS tables and their triggers are created by hand in onCreate, so drift's generated migrations do not
    // know about them. Fail loudly rather than let an upgraded install silently lack them: whoever raises
    // schemaVersion must write the step, and re-run the relevant FTS statements if they did not exist yet.
    onUpgrade: (m, from, to) async {
      if (from < 1 || from > 4) {
        throw UnsupportedError('No migration from schema $from to $to. Write one in AppDatabase.migration.');
      }
      if (from < 2) {
        await m.createTable(folders);
        await m.createTable(sections);
        await m.createTable(checklist);
        await m.createTable(tags);
        // The next sync skips the Sheet while its modified time is unchanged. Forget it, so the first sync after
        // the upgrade pulls the four new tabs even if nobody has edited the Sheet since.
        await customStatement('DELETE FROM device_state WHERE key = ?', [DeviceStateKeys.lastDriveModifiedTime]);
      }
      if (from < 3) {
        for (final sql in checklistFtsStatements) {
          await customStatement(sql);
        }
        await customStatement(
          'INSERT INTO checklist_fts (id, task_id, title) SELECT id, task_id, title FROM checklist',
        );
      }
      if (from < 4) {
        await m.createTable(attachments);
        // Pull the `attachments` tab on the next sync even if the Sheet has not been edited since the upgrade.
        await customStatement('DELETE FROM device_state WHERE key = ?', [DeviceStateKeys.lastDriveModifiedTime]);
      }
    },
  );

  Future<String?> getDeviceState(String key) async {
    final row = await (select(deviceState)..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  /// The rows whose key starts with [prefix], by key with the prefix removed.
  Future<Map<String, String>> deviceStateWithPrefix(String prefix) async {
    final rows = await select(deviceState).get();
    return {
      for (final r in rows)
        if (r.key.startsWith(prefix)) r.key.substring(prefix.length): r.value,
    };
  }

  Future<void> deleteDeviceState(Iterable<String> keys) =>
      (delete(deviceState)..where((t) => t.key.isIn(keys.toList()))).go();

  Future<void> setDeviceState(String key, String value) =>
      into(deviceState).insertOnConflictUpdate(DeviceStateCompanion.insert(key: key, value: value));

  /// This install's short ID (`win-1a2b`, `and-9f3c`), written in the `device` column of every row it
  /// writes. Generated once and kept.
  Future<String> ensureDeviceId(String prefix, {Random? random}) async {
    final existing = await getDeviceState(DeviceStateKeys.deviceId);
    if (existing != null) return existing;
    final rng = random ?? Random.secure();
    final id = '$prefix-${rng.nextInt(0x10000).toRadixString(16).padLeft(4, '0')}';
    await setDeviceState(DeviceStateKeys.deviceId, id);
    return id;
  }

  /// Live tasks (not tombstoned) whose title, notes, or live checklist item titles match [text], best match first.
  Future<List<Task>> searchTasks(String text, {int limit = 50}) async {
    final query = toFtsQuery(text);
    if (query == null) return const [];
    final rows = await customSelect(
      'SELECT t.* FROM ('
      '  SELECT id, MIN(r) AS best_rank FROM ('
      '    SELECT tasks_fts.id AS id, tasks_fts.rank AS r '
      '    FROM tasks_fts JOIN tasks t ON t.id = tasks_fts.id '
      '    WHERE tasks_fts MATCH ?1 AND t.deleted = 0 '
      '    UNION ALL '
      '    SELECT c.task_id AS id, checklist_fts.rank AS r '
      '    FROM checklist_fts JOIN checklist c ON c.id = checklist_fts.id '
      '    JOIN tasks t ON t.id = c.task_id '
      '    WHERE checklist_fts MATCH ?1 AND c.deleted = 0 AND t.deleted = 0'
      '  ) GROUP BY id ORDER BY best_rank LIMIT ?2'
      ') ranked '
      'JOIN tasks t ON t.id = ranked.id '
      'ORDER BY ranked.best_rank',
      variables: [Variable.withString(query), Variable.withInt(limit)],
      readsFrom: {tasks, checklist},
    ).get();
    return rows.map((r) => tasks.map(r.data)).toList();
  }

  /// For each task with a live checklist item matching [text], returns one matching checklist title.
  Future<Map<String, String>> matchedChecklistTitles(String text) async {
    final query = toFtsQuery(text);
    if (query == null) return const {};
    final rows = await customSelect(
      'SELECT c.task_id AS task_id, c.title AS title '
      'FROM checklist_fts JOIN checklist c ON c.id = checklist_fts.id '
      'JOIN tasks t ON t.id = c.task_id '
      'WHERE checklist_fts MATCH ?1 AND c.deleted = 0 AND t.deleted = 0 '
      'ORDER BY checklist_fts.rank, c.sort_order',
      variables: [Variable.withString(query)],
      readsFrom: {checklist, tasks},
    ).get();
    final out = <String, String>{};
    for (final r in rows) {
      out.putIfAbsent(r.read<String>('task_id'), () => r.read<String>('title'));
    }
    return out;
  }
}
