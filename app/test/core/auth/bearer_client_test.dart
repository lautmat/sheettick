import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sheettick/core/auth/bearer_client.dart';

void main() {
  late List<String?> seenAuth;
  late int tokenCalls;
  late DateTime now;
  late int nextStatus;

  BearerClient client({Future<String> Function()? token, Duration maxAge = const Duration(minutes: 30)}) => BearerClient(
    token ?? () async => 'token-${++tokenCalls}',
    maxAge: maxAge,
    clock: () => now,
    inner: MockClient((req) async {
      seenAuth.add(req.headers['Authorization']);
      return http.Response('{}', nextStatus);
    }),
  );

  setUp(() {
    seenAuth = [];
    tokenCalls = 0;
    now = DateTime.utc(2026, 10, 19, 12);
    nextStatus = 200;
  });

  test('adds the bearer token to every request', () async {
    final c = client();
    await c.get(Uri.parse('https://example.test/a'));
    expect(seenAuth, ['Bearer token-1']);
  });

  test('reuses a token while it is fresh, asks again after maxAge', () async {
    final c = client();
    await c.get(Uri.parse('https://example.test/a'));
    now = now.add(const Duration(minutes: 29));
    await c.get(Uri.parse('https://example.test/b'));
    expect(seenAuth, ['Bearer token-1', 'Bearer token-1']);
    expect(tokenCalls, 1);

    now = now.add(const Duration(minutes: 2));
    await c.get(Uri.parse('https://example.test/c'));
    expect(seenAuth.last, 'Bearer token-2');
  });

  test('a 401 is retried once with a fresh token, keeping the method and body', () async {
    final c = BearerClient(
      () async => 'token-${++tokenCalls}',
      clock: () => now,
      inner: MockClient((req) async {
        seenAuth.add(req.headers['Authorization']);
        expect(req.method, 'POST');
        expect(req.body, '{"a":1}');
        return http.Response('{}', seenAuth.length == 1 ? 401 : 200);
      }),
    );
    final r = await c.post(Uri.parse('https://example.test/a'), body: '{"a":1}');
    expect(r.statusCode, 200);
    expect(seenAuth, ['Bearer token-1', 'Bearer token-2']);
  });

  test('a second 401 drops the token and is not retried again', () async {
    final c = client();
    nextStatus = 401;
    final r = await c.get(Uri.parse('https://example.test/a'));
    expect(r.statusCode, 401);
    expect(seenAuth, ['Bearer token-1', 'Bearer token-2']);

    nextStatus = 200;
    await c.get(Uri.parse('https://example.test/b'));
    expect(seenAuth.last, 'Bearer token-3');
  });

  test('concurrent requests at expiry share one token fetch', () async {
    final gate = Completer<String>();
    var fetches = 0;
    final c = client(token: () {
      fetches++;
      return gate.future;
    });
    final calls = [for (var i = 0; i < 5; i++) c.get(Uri.parse('https://example.test/$i'))];
    await Future<void>.delayed(Duration.zero);
    expect(fetches, 1);
    gate.complete('shared-token');
    await Future.wait(calls);
    expect(seenAuth, List.filled(5, 'Bearer shared-token'));
    expect(fetches, 1);
  });

  test('a failed token fetch does not poison the next request', () async {
    var attempt = 0;
    final c = client(token: () async => ++attempt == 1 ? throw StateError('offline') : 'second-try');
    await expectLater(c.get(Uri.parse('https://example.test/a')), throwsStateError);
    await c.get(Uri.parse('https://example.test/b'));
    expect(seenAuth, ['Bearer second-try']);
  });

  test('other error statuses keep the token', () async {
    final c = client();
    nextStatus = 500;
    await c.get(Uri.parse('https://example.test/a'));
    await c.get(Uri.parse('https://example.test/b'));
    expect(tokenCalls, 1);
  });

  test('a failing token provider fails the request instead of sending it unauthenticated', () async {
    final c = client(token: () async => throw StateError('revoked'));
    await expectLater(c.get(Uri.parse('https://example.test/a')), throwsStateError);
    expect(seenAuth, isEmpty);
  });
}
