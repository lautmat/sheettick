import 'dart:io' show Directory;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../attachments/attachment_cache.dart';
import '../attachments/attachment_prune.dart';
import '../attachments/attachment_drive_backend.dart';
import '../attachments/attachment_sync.dart';
import '../auth/auth_service.dart' show AuthException;
import '../db/database.dart';
import '../providers.dart' show kAppVersion;
import '../sheets/bootstrap.dart';
import '../sheets/sheet_schema.dart';
import '../time.dart';
import '../sheets/sheets_backend.dart';
import 'local_store.dart';
import 'local_writer.dart';
import 'sync_engine.dart';
import 'sync_errors.dart';
import 'sync_log.dart';

/// What one background run came to.
enum BackgroundSyncOutcome {
  /// A cycle ran.
  synced,

  /// Nothing to do: this device has never set up the spreadsheet (the first cycle is the app's, which can show
  /// errors), so the job waits for the app to be opened and signed in.
  notSetUp,

  /// Nothing to do: nobody is signed in, or Google would need the user to say yes again. The app asks when opened.
  signedOut,

  /// The spreadsheet itself needs the user (deleted, or a layout this version does not understand). Retrying would
  /// not help; the app says what is wrong when opened.
  blocked,

  /// The cycle failed (offline, a Google error, a busy database). Rows stay dirty, and the job should be tried again
  /// later with backoff.
  retry,
}

/// One background sync cycle for the periodic job (`docs/sync-protocol.md`): the same [SyncEngine] the app runs, with no
/// UI. It never asks the user for anything.
///
/// - [openClient] gives an authenticated client without any interaction, or null when that is not possible.
/// - [replanReminders] makes the reminders again from the database; it runs only when the cycle changed local rows
///   (step 6), and a failure in it does not undo the sync.
///
/// A failed cycle loses nothing: rows are marked synced only after the Sheet accepted them.
///
/// How the run went is recorded on the device ([DeviceStateKeys.lastBackgroundSync]) for the app to show.
Future<BackgroundSyncOutcome> runBackgroundSync({
  required AppDatabase db,
  required Future<http.Client?> Function() openClient,
  required SheetsBackend Function(http.Client client) backendFactory,
  required String deviceIdPrefix,
  required Future<void> Function() replanReminders,
  AttachmentDriveBackend Function(http.Client client)? driveFactory,
  Future<AttachmentCache?> Function()? openCache,
  String? deviceZone,
  DateTime Function()? clock,
}) async {
  final (:outcome, :error) = await _run(
    db: db,
    openClient: openClient,
    backendFactory: backendFactory,
    deviceIdPrefix: deviceIdPrefix,
    replanReminders: replanReminders,
    driveFactory: driveFactory,
    openCache: openCache,
    deviceZone: deviceZone,
  );
  final at = (clock ?? DateTime.now)();
  try {
    await db.setDeviceState(
      DeviceStateKeys.lastBackgroundSync,
      '${formatUtc(at)}|${outcome.name}',
    );
  } catch (e) {
    debugPrint('Background sync could not record its outcome: $e');
  }
  await recordSyncLog(
    db,
    SyncLogEntry(at: at, source: SyncSource.background, outcome: outcome.name, error: error),
  );
  return outcome;
}

Future<({BackgroundSyncOutcome outcome, String? error})> _run({
  required AppDatabase db,
  required Future<http.Client?> Function() openClient,
  required SheetsBackend Function(http.Client client) backendFactory,
  required String deviceIdPrefix,
  required Future<void> Function() replanReminders,
  AttachmentDriveBackend Function(http.Client client)? driveFactory,
  Future<AttachmentCache?> Function()? openCache,
  String? deviceZone,
}) async {
  final store = DriftLocalStore(db);
  if (await store.getState(DeviceStateKeys.spreadsheetId) == null) {
    return (outcome: BackgroundSyncOutcome.notSetUp, error: null);
  }

  http.Client? client;
  try {
    client = await openClient();
  } on AuthException catch (e) {
    return (outcome: BackgroundSyncOutcome.signedOut, error: '$e');
  } catch (e) {
    debugPrint('Background sync could not open a Google client: $e');
    return (outcome: BackgroundSyncOutcome.retry, error: '$e');
  }
  if (client == null) return (outcome: BackgroundSyncOutcome.signedOut, error: null);

  try {
    final backend = backendFactory(client);
    final deviceId = await db.ensureDeviceId(deviceIdPrefix);
    final knownSchema = int.tryParse(await store.getState(DeviceStateKeys.lastSheetSchemaVersion) ?? '');
    if (knownSchema == null || knownSchema < kSheetSchemaVersion) {
      await SheetBootstrap(backend: backend, db: db, deviceId: deviceId, appVersion: kAppVersion).run();
    }
    final rows = await store.rowsById('attachments');
    final hasPendingUpload = rows.values.any(
      (r) => r.fields['deleted'] != true && ((r.fields['drive_file_id'] as String?) ?? '').isEmpty,
    );
    AttachmentCache? cache;
    if (hasPendingUpload) {
      cache = await (openCache != null
          ? openCache()
          : getApplicationSupportDirectory().then((d) => AttachmentCache(Directory(p.join(d.path, 'attachments')))));
      if (cache != null) {
        await uploadPendingAttachments(
          writer: LocalWriter(store, deviceId: deviceId),
          drive: (driveFactory ?? GoogleAttachmentDriveBackend.new)(client),
          cache: cache,
        );
      }
    }
    final result = await SyncEngine(backend: backend, store: store, deviceId: deviceId, deviceZone: deviceZone).sync();
    try {
      final pruneCache = cache ??
          await (openCache != null
              ? openCache()
              : getApplicationSupportDirectory().then((d) => AttachmentCache(Directory(p.join(d.path, 'attachments')))));
      if (pruneCache != null) await pruneAttachmentCache(store: store, cache: pruneCache);
    } catch (e) {
      // Best effort: leftover files are harmless and the next run tries again.
      debugPrint('Background sync could not prune the attachment cache: $e');
    }
    if (result.changedIds.values.any((ids) => ids.isNotEmpty)) {
      try {
        await replanReminders();
      } catch (e) {
        // The rows are saved; the app plans the reminders again the next time it is opened.
        debugPrint('Background sync could not plan reminders: $e');
      }
    }
    return (outcome: BackgroundSyncOutcome.synced, error: null);
  } catch (e) {
    if (isAuthFailure(e)) return (outcome: BackgroundSyncOutcome.signedOut, error: '$e');
    if (isBlockedBySpreadsheet(e)) return (outcome: BackgroundSyncOutcome.blocked, error: '$e');
    debugPrint('Background sync failed: $e');
    return (outcome: BackgroundSyncOutcome.retry, error: '$e');
  } finally {
    client.close();
  }
}

/// The line the app shows about the background sync, from the recorded [raw] value (`<UTC time>|<outcome name>`), or null
/// when it has not run. [now] is the current time.
String describeBackgroundSync(String? raw, DateTime now) {
  final parts = (raw ?? '').split('|');
  final at = parts.length == 2 ? DateTime.tryParse(parts[0]) : null;
  if (at == null) return 'Background sync: has not run yet';
  final outcome = BackgroundSyncOutcome.values.where((o) => o.name == parts[1]).firstOrNull;
  final what = switch (outcome) {
    BackgroundSyncOutcome.synced => 'synced',
    BackgroundSyncOutcome.notSetUp => 'waiting for the first sync in the app',
    BackgroundSyncOutcome.signedOut => 'skipped, Google needs you to sign in in the app',
    BackgroundSyncOutcome.blocked => 'stopped, the spreadsheet needs attention',
    BackgroundSyncOutcome.retry => 'failed, will try again',
    null => 'unknown result',
  };
  return 'Background sync: $what, ${_ago(now.difference(at.toUtc()))}';
}

String _ago(Duration d) {
  // A time in the future (clock skew, or a bad value in the database) is not "-2 d ago".
  if (d.isNegative || d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}
