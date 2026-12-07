import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show FlutterError, FlutterErrorDetails, FlutterExceptionHandler, kReleaseMode;
import 'package:sentry/sentry.dart';

import '../db/database.dart';
import '../time.dart';

/// Optional Sentry DSN supplied at release build time via `--dart-define=SENTRY_DSN=...` or `dart_defines*.json`.
/// Empty means release errors are scrubbed and stored locally on-device only without uploading.
const kSentryDsn = String.fromEnvironment('SENTRY_DSN');

/// Maximum number of sanitized crash entries kept per device in `device_state`.
const kMaxCrashLogEntries = 20;

final _jsonSensitiveFieldRe = RegExp(
  r'"(title|content|notes|name|tags|text|filename|file_name|drive_file_id|query|spreadsheet_id)"\s*:\s*"[^"]*"',
  caseSensitive: false,
);
final _urlRe = RegExp(r'''(?:https?|file)://[^\s\)\]\>"']+''', caseSensitive: false);
final _emailRe = RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}');
final _winHomeRe = RegExp(r'''[A-Za-z]:\\Users\\[^\\\s"']+''', caseSensitive: false);
final _unixPathRe = RegExp(r'''(?:/data/user/\d+/[^\s"']+|/storage/emulated/\d+/[^\s"']+|/(?:Users|home)/[^\s/"']+)''');
final _doubleQuotedRe = RegExp(r'"[^"\r\n]*"');
final _singleQuotedRe = RegExp(r"'[^'\r\n]*'");
final _rowValuesRe = RegExp(r'(\b(?:args|values|row)\s*[:=]\s*)\[[^\]]{0,500}\]', caseSensitive: false);

/// Removes user task text, URLs, emails, file-system home paths, and quoted literals before a crash string is stored
/// or sent off-device.
String scrubCrashText(String? input, {int maxLength = 500}) {
  if (input == null) return '';
  var text = input.trim();
  if (text.isEmpty) return '';

  text = text.replaceAllMapped(_jsonSensitiveFieldRe, (m) => '"${m.group(1)}":"<redacted>"');
  text = text.replaceAll(_urlRe, '<url>');
  text = text.replaceAll(_emailRe, '<email>');
  text = text.replaceAll(_winHomeRe, '<home>');
  text = text.replaceAll(_unixPathRe, '<path>');
  text = text.replaceAllMapped(_rowValuesRe, (m) => '${m.group(1)}[<redacted>]');
  text = text.replaceAll(_doubleQuotedRe, '"<redacted>"');
  text = text.replaceAll(_singleQuotedRe, "'<redacted>'");

  if (text.length > maxLength) {
    text = '${text.substring(0, maxLength - 3)}...';
  }
  return text;
}

/// Strips all PII and potential task payload fields from an outgoing Sentry event.
SentryEvent scrubSentryEvent(SentryEvent event, Hint hint) {
  event.user = null;
  event.breadcrumbs = null;
  event.request = null;
  // Clear deprecated `extra` too in case third-party plugins attach context there.
  // ignore: deprecated_member_use
  event.extra = null;
  if (event.culprit != null) {
    event.culprit = scrubCrashText(event.culprit, maxLength: 160);
  }
  if (event.message != null) {
    event.message = SentryMessage(scrubCrashText(event.message!.formatted));
  }
  if (event.exceptions != null) {
    for (final ex in event.exceptions!) {
      if (ex.value != null) {
        ex.value = scrubCrashText(ex.value);
      }
      ex.throwable = null;
    }
  }
  return event;
}

String? _formatCompactStack(StackTrace? stack) {
  if (stack == null) return null;
  final lines = stack
      .toString()
      .split('\n')
      .map((l) => l.trimRight())
      .where((l) => l.isNotEmpty)
      .take(8)
      .join('\n');
  final scrubbed = scrubCrashText(lines, maxLength: 600);
  return scrubbed.isEmpty ? null : scrubbed;
}

/// One sanitized crash recorded on this device in `device_state` (never synced).
class CrashLogEntry {
  const CrashLogEntry({
    required this.at,
    required this.kind,
    required this.type,
    required this.message,
    this.stack,
  });

  final DateTime at;
  final String kind;
  final String type;
  final String message;
  final String? stack;

  Map<String, Object?> toJson() => {
    'at': formatUtc(at),
    'kind': kind,
    'type': type,
    'message': message,
    if (stack != null && stack!.isNotEmpty) 'stack': stack,
  };

  static CrashLogEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final at = DateTime.tryParse('${raw['at'] ?? ''}')?.toUtc();
    if (at == null) return null;
    final kind = '${raw['kind'] ?? ''}'.trim();
    final type = '${raw['type'] ?? ''}'.trim();
    final message = '${raw['message'] ?? ''}'.trim();
    if (kind.isEmpty || type.isEmpty || message.isEmpty) return null;
    final stackRaw = raw['stack'];
    final stack = stackRaw is String && stackRaw.trim().isNotEmpty ? stackRaw.trim() : null;
    return CrashLogEntry(at: at, kind: kind, type: type, message: message, stack: stack);
  }
}

List<CrashLogEntry> parseCrashLog(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [for (final item in decoded) ?CrashLogEntry.fromJson(item)];
  } catch (_) {
    return const [];
  }
}

String encodeCrashLog(List<CrashLogEntry> entries) => jsonEncode([for (final e in entries) e.toJson()]);

Future<List<CrashLogEntry>> loadCrashLog(AppDatabase db) async =>
    parseCrashLog(await db.getDeviceState(DeviceStateKeys.crashLog));

Future<void> _crashLogQueue = Future<void>.value();

/// Prepends a sanitized [entry] to `device_state.crash_log`, trimming to [limit]. Serialized so back-to-back
/// exceptions never overwrite each other; never throws.
Future<void> recordCrashLog(AppDatabase db, CrashLogEntry entry, {int limit = kMaxCrashLogEntries}) {
  final next = _crashLogQueue.then((_) => _writeCrashLog(db, entry, limit: limit));
  _crashLogQueue = next.catchError((Object _, StackTrace _) {});
  return next;
}

Future<void> _writeCrashLog(AppDatabase db, CrashLogEntry entry, {required int limit}) async {
  try {
    final current = await loadCrashLog(db);
    final sanitized = CrashLogEntry(
      at: entry.at.toUtc(),
      kind: entry.kind,
      type: scrubCrashText(entry.type, maxLength: 80),
      message: scrubCrashText(entry.message, maxLength: 250),
      stack: entry.stack == null ? null : scrubCrashText(entry.stack, maxLength: 600),
    );
    final next = [sanitized, ...current].take(limit).toList();
    await db.setDeviceState(DeviceStateKeys.crashLog, encodeCrashLog(next));
  } catch (_) {
    // Recording diagnostics must never trigger a secondary crash.
  }
}

String formatCrashLogForClipboard(List<CrashLogEntry> entries) {
  final buffer = StringBuffer();
  for (final e in entries) {
    buffer.writeln('[${formatUtc(e.at)}] ${e.kind} · ${e.type}: ${e.message}');
    if (e.stack != null) {
      buffer.writeln(e.stack);
    }
    buffer.writeln();
  }
  return buffer.toString().trim();
}

typedef CrashReportSink = Future<void> Function(CrashLogEntry entry, StackTrace? stackTrace);

/// Captures unhandled release errors, strips all user task text/PII, persists a local ring buffer, and forwards to
/// Sentry when [kSentryDsn] is configured.
class CrashReporter {
  CrashReporter._(
    this.sentryEnabled,
    this._previousFlutterError,
    this._previousPlatformError,
  );

  final bool sentryEnabled;
  final FlutterExceptionHandler? _previousFlutterError;
  final bool Function(Object, StackTrace)? _previousPlatformError;
  Future<void> _pending = Future<void>.value();
  bool _disposed = false;

  /// Waits for any in-flight crash writes/sends (used in tests).
  Future<void> flush() => _pending;

  /// Installs release crash handlers when [releaseMode] is true; returns `null` in debug/profile builds.
  static Future<CrashReporter?> install({
    String dsn = kSentryDsn,
    required String release,
    AppDatabase Function()? database,
    CrashReportSink? sink,
    bool releaseMode = kReleaseMode,
    DateTime Function()? now,
  }) async {
    if (!releaseMode) return null;

    var sentryReady = false;
    final trimmedDsn = dsn.trim();
    if (sink == null && trimmedDsn.isNotEmpty) {
      try {
        await Sentry.init((options) {
          options.dsn = trimmedDsn;
          options.release = release;
          options.sendDefaultPii = false;
          options.maxBreadcrumbs = 0;
          options.attachStacktrace = true;
          options.beforeSend = scrubSentryEvent;
        });
        sentryReady = true;
      } catch (_) {
        sentryReady = false;
      }
    }

    Future<void> handle(String kind, Object error, StackTrace? stack) async {
      final entry = CrashLogEntry(
        at: (now ?? () => DateTime.now().toUtc())(),
        kind: kind,
        type: '${error.runtimeType}',
        message: scrubCrashText('$error', maxLength: 250),
        stack: _formatCompactStack(stack),
      );
      final db = database?.call();
      if (db != null) {
        await recordCrashLog(db, entry);
      }
      if (sink != null) {
        try {
          await sink(entry, stack);
        } catch (_) {
          // Never throw out of crash reporting.
        }
      } else if (sentryReady) {
        try {
          // Sentry runs `scrubSentryEvent` via `beforeSend`, stripping task content/PII before sending.
          await Sentry.captureException(error, stackTrace: stack);
        } catch (_) {
          // Never throw out of crash reporting.
        }
      }
    }

    late final CrashReporter reporter;

    void enqueue(String kind, Object error, StackTrace? stack) {
      reporter._pending = reporter._pending.then((_) => handle(kind, error, stack));
    }

    final prevFlutter = FlutterError.onError;
    final prevPlatform = PlatformDispatcher.instance.onError;

    FlutterError.onError = (FlutterErrorDetails details) {
      prevFlutter?.call(details);
      enqueue('flutter', details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      enqueue('platform', error, stack);
      if (prevPlatform != null) return prevPlatform(error, stack);
      return true;
    };

    reporter = CrashReporter._(
      sentryReady,
      prevFlutter,
      prevPlatform,
    );
    return reporter;
  }

  /// Restores the original global handlers (used in tests).
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    FlutterError.onError = _previousFlutterError;
    PlatformDispatcher.instance.onError = _previousPlatformError;
  }
}
