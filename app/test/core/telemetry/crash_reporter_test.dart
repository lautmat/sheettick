import 'dart:ui' show PlatformDispatcher;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show FlutterError, FlutterErrorDetails;
import 'package:flutter_test/flutter_test.dart';
import 'package:sentry/sentry.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/telemetry/crash_reporter.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('scrubCrashText strips task text, URLs, emails, paths, and SQL row payloads', () {
    const raw =
        'SyncException: failed on row: [t-1, Buy birthday gift, notes] '
        'for task "Call Alice at 5pm" (\'secret note\') '
        'json={"title":"Secret Task","filename":"passport.pdf"} '
        'url=https://docs.google.com/spreadsheets/d/abc123 '
        'owner=lauren@example.com '
        r'path=C:\Users\Lauren\Documents\sheettick\data.sqlite '
        'android=/data/user/0/com.lmathieu.sheettick/cache/file.pdf';

    final clean = scrubCrashText(raw);
    expect(clean, contains('SyncException:'));
    expect(clean, isNot(contains('Buy birthday gift')));
    expect(clean, isNot(contains('Call Alice at 5pm')));
    expect(clean, isNot(contains('secret note')));
    expect(clean, isNot(contains('Secret Task')));
    expect(clean, isNot(contains('passport.pdf')));
    expect(clean, isNot(contains('abc123')));
    expect(clean, isNot(contains('lauren@example.com')));
    expect(clean, isNot(contains('Lauren')));
    expect(clean, isNot(contains('file.pdf')));
    expect(clean, contains('<url>'));
    expect(clean, contains('<email>'));
    expect(clean, contains('<home>'));
    expect(clean, contains('<path>'));
    expect(clean, contains('<redacted>'));
  });

  test('scrubSentryEvent clears PII interfaces and scrubs messages and exceptions', () {
    final event = SentryEvent(
      culprit: 'sync "Private task"',
      message: SentryMessage(
        'Failed task "Secret" for user@example.com',
        template: 'Failed task %s',
        params: ['Secret'],
      ),
      user: SentryUser(id: 'u-1', email: 'user@example.com', name: 'Lauren'),
      breadcrumbs: [Breadcrumb(message: 'Opened task "Pay rent"')],
      request: SentryRequest(url: 'https://example.com/private'),
      // ignore: deprecated_member_use
      extra: {'taskTitle': 'Secret'},
      exceptions: [
        SentryException(
          type: 'FormatException',
          value: 'Bad date in "Dentist tomorrow" at https://example.com/a',
        ),
      ],
    );

    final scrubbed = scrubSentryEvent(event, Hint());
    expect(scrubbed.user, isNull);
    expect(scrubbed.breadcrumbs, isNull);
    expect(scrubbed.request, isNull);
    // ignore: deprecated_member_use
    expect(scrubbed.extra, isNull);
    expect(scrubbed.culprit, isNot(contains('Private task')));
    expect(scrubbed.message!.formatted, isNot(contains('Secret')));
    expect(scrubbed.message!.formatted, isNot(contains('user@example.com')));
    expect(scrubbed.message!.params, isNull);
    expect(scrubbed.exceptions!.single.type, 'FormatException');
    expect(scrubbed.exceptions!.single.value, isNot(contains('Dentist tomorrow')));
    expect(scrubbed.exceptions!.single.value, isNot(contains('https://example.com/a')));
  });

  test('recordCrashLog scrubs stored entries and caps history at kMaxCrashLogEntries', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    for (var i = 0; i < kMaxCrashLogEntries + 5; i++) {
      await recordCrashLog(
        db,
        CrashLogEntry(
          at: DateTime.utc(2026, 12, 7, 10, i),
          kind: 'flutter',
          type: 'StateError',
          message: 'Bad state on "Task $i" user@example.com',
        ),
      );
    }

    final loaded = await loadCrashLog(db);
    expect(loaded, hasLength(kMaxCrashLogEntries));
    expect(loaded.first.message, isNot(contains('Task')));
    expect(loaded.first.message, isNot(contains('user@example.com')));
    expect(loaded.first.message, contains('<redacted>'));
    expect(loaded.first.message, contains('<email>'));
  });

  test('CrashReporter.install does nothing when releaseMode is false', () async {
    final origFlutter = FlutterError.onError;
    final origPlatform = PlatformDispatcher.instance.onError;

    final reporter = await CrashReporter.install(
      release: 'sheettick@0.1.0',
      dsn: 'https://public@example.ingest.sentry.io/1',
      releaseMode: false,
    );

    expect(reporter, isNull);
    expect(FlutterError.onError, same(origFlutter));
    expect(PlatformDispatcher.instance.onError, same(origPlatform));
  });

  test('CrashReporter captures, scrubs, chains previous handlers, and restores on dispose', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final origFlutter = FlutterError.onError;
    final origPlatform = PlatformDispatcher.instance.onError;
    addTearDown(() {
      FlutterError.onError = origFlutter;
      PlatformDispatcher.instance.onError = origPlatform;
    });

    var prevFlutterCount = 0;
    var prevPlatformCount = 0;
    FlutterError.onError = (_) => prevFlutterCount++;
    PlatformDispatcher.instance.onError = (_, _) {
      prevPlatformCount++;
      return true;
    };

    final sent = <CrashLogEntry>[];
    final reporter = await CrashReporter.install(
      release: 'sheettick@0.1.0',
      database: () => db,
      sink: (entry, _) async => sent.add(entry),
      releaseMode: true,
      now: () => DateTime.utc(2026, 12, 7, 12, 0),
    );
    expect(reporter, isNotNull);

    FlutterError.onError!(
      FlutterErrorDetails(
        exception: StateError('Bad item "Secret grocery item"'),
        stack: StackTrace.current,
      ),
    );
    final handled = PlatformDispatcher.instance.onError!(
      ArgumentError('Invalid attachment https://drive.google.com/file/d/secret'),
      StackTrace.current,
    );

    await reporter!.flush();
    reporter.dispose();

    expect(handled, isTrue);
    expect(prevFlutterCount, 1);
    expect(prevPlatformCount, 1);
    expect(sent, hasLength(2));
    expect(sent[0].kind, 'flutter');
    expect(sent[0].type, 'StateError');
    expect(sent[0].message, isNot(contains('Secret grocery item')));
    expect(sent[1].kind, 'platform');
    expect(sent[1].type, 'ArgumentError');
    expect(sent[1].message, isNot(contains('drive.google.com')));

    final stored = await loadCrashLog(db);
    expect(stored, hasLength(2));
  });
}
