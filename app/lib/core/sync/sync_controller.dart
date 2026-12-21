import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../attachments/attachment_prune.dart';
import '../attachments/attachment_sync.dart';
import '../auth/auth_controller.dart';
import '../db/database.dart';
import '../providers.dart';
import '../sheets/bootstrap.dart';
import '../sheets/sheet_schema.dart';
import 'local_writer.dart';
import 'offline.dart';
import 'sync_engine.dart';
import 'sync_errors.dart';
import 'sync_log.dart';

/// [offline] is not a failure: the device cannot reach Google right now, everything stays saved locally and the
/// next cycle (timer, resume, Sync now) tries again.
enum SyncPhase { idle, syncing, needsSignIn, offline, error }

class SyncStatus {
  const SyncStatus(this.phase, {this.lastSyncedAt, this.message});

  final SyncPhase phase;
  final DateTime? lastSyncedAt;

  /// A short explanation for [SyncPhase.error].
  final String? message;

  bool get isSyncing => phase == SyncPhase.syncing;
}

/// Runs sync cycles on the triggers of `docs/sync-protocol.md`: when asked (start, app resumed, "Sync now"),
/// [requestSoon] after a local edit (debounced), and every [period] while the app is open. The first cycle on a
/// device also bootstraps the spreadsheet.
class SyncController extends Notifier<SyncStatus> {
  static const debounce = Duration(seconds: 3);
  static const period = Duration(minutes: 2);
  static const busyRetryDelay = Duration(milliseconds: 500);

  Timer? _debounceTimer;
  bool _prunedCache = false;
  bool _disposed = false;

  @override
  SyncStatus build() {
    _disposed = false;
    // Signing in (or restoring a session at startup) is a sync trigger.
    ref.listen(sheetsBackendProvider, (previous, next) {
      if (next != null) sync();
    });
    final periodic = Timer.periodic(period, (_) => sync());
    ref.onDispose(() {
      _disposed = true;
      periodic.cancel();
      _debounceTimer?.cancel();
    });
    return const SyncStatus(SyncPhase.idle);
  }

  /// Schedules a cycle shortly after the last local edit.
  void requestSoon() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, sync);
  }

  /// Removes cached attachment files that no live attachment row uses (deleted rows past the undo window, and
  /// cache folders with no row). Runs once per app session, signed in or not: a local delete needs no network.
  Future<void> _pruneAttachmentCache() async {
    if (_prunedCache) return;
    _prunedCache = true;
    try {
      final cache = await ref.read(attachmentCacheProvider.future);
      await pruneAttachmentCache(store: ref.read(localStoreProvider), cache: cache);
    } catch (e) {
      // Best effort: leftover files are harmless and the next session tries again.
      debugPrint('Could not prune the attachment cache: $e');
    }
  }

  Future<void> sync() async {
    if (state.isSyncing) return;
    unawaited(_pruneAttachmentCache());
    final backend = ref.read(sheetsBackendProvider);
    if (backend == null) {
      state = SyncStatus(SyncPhase.needsSignIn, lastSyncedAt: state.lastSyncedAt);
      return;
    }
    final db = ref.read(appDatabaseProvider);
    state = SyncStatus(SyncPhase.syncing, lastSyncedAt: state.lastSyncedAt);
    for (var attempt = 0; ; attempt++) {
      try {
        final store = ref.read(localStoreProvider);
        final deviceId = await ref.read(deviceIdProvider.future);
        final knownSchema = int.tryParse(await store.getState(DeviceStateKeys.lastSheetSchemaVersion) ?? '');
        if (await store.getState(DeviceStateKeys.spreadsheetId) == null ||
            knownSchema == null ||
            knownSchema < kSheetSchemaVersion) {
          await SheetBootstrap(backend: backend, db: db, deviceId: deviceId, appVersion: kAppVersion).run();
        }
        final drive = ref.read(attachmentDriveProvider);
        if (drive != null) {
          final rows = await store.rowsById('attachments');
          final hasPendingUpload = rows.values.any(
            (r) => r.fields['deleted'] != true && ((r.fields['drive_file_id'] as String?) ?? '').isEmpty,
          );
          if (hasPendingUpload) {
            final cache = await ref.read(attachmentCacheProvider.future);
            await uploadPendingAttachments(
              writer: LocalWriter(store, deviceId: deviceId),
              drive: drive,
              cache: cache,
            );
          }
        }
        final deviceZone = ref.read(deviceZoneProvider).value;
        await SyncEngine(backend: backend, store: store, deviceId: deviceId, deviceZone: deviceZone).sync();
        if (_disposed) return;
        final now = DateTime.now();
        state = SyncStatus(SyncPhase.idle, lastSyncedAt: now);
        await recordSyncLog(
          db,
          SyncLogEntry(at: now, source: SyncSource.foreground, outcome: 'synced'),
        );
        return;
      } catch (e) {
        if (isDatabaseBusyError(e) && attempt == 0) {
          await Future<void>.delayed(busyRetryDelay);
          if (_disposed) return;
          continue;
        }
        if (_disposed) return;
        final now = DateTime.now();
        if (isAuthFailure(e)) {
          const message = 'Google no longer accepts this sign-in. Please sign in again.';
          ref.read(authControllerProvider.notifier).sessionExpired(message);
          state = SyncStatus(SyncPhase.needsSignIn, lastSyncedAt: state.lastSyncedAt);
          await recordSyncLog(
            db,
            SyncLogEntry(at: now, source: SyncSource.foreground, outcome: 'needsSignIn', error: message),
          );
        } else if (isOfflineError(e)) {
          state = SyncStatus(SyncPhase.offline, lastSyncedAt: state.lastSyncedAt);
          await recordSyncLog(
            db,
            SyncLogEntry(at: now, source: SyncSource.foreground, outcome: 'offline'),
          );
        } else {
          final msg = _describe(e);
          state = SyncStatus(SyncPhase.error, lastSyncedAt: state.lastSyncedAt, message: msg);
          await recordSyncLog(
            db,
            SyncLogEntry(at: now, source: SyncSource.foreground, outcome: 'error', error: msg),
          );
        }
        return;
      }
    }
  }

  String _describe(Object e) {
    if (isDatabaseBusyError(e)) {
      return 'The local database is busy with another sync. It will try again shortly.';
    }
    return switch (e) {
      SpreadsheetMissingException() => 'The SheetTick spreadsheet was deleted or trashed in Google Drive.',
      SchemaTooNewException() => 'The spreadsheet was written by a newer version of SheetTick. Update the app.',
      SchemaMismatchException() => 'A header row in the spreadsheet was changed by hand: $e',
      _ => '$e',
    };
  }
}

final syncControllerProvider = NotifierProvider<SyncController, SyncStatus>(SyncController.new);
