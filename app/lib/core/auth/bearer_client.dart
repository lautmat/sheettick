import 'package:http/http.dart' as http;

/// An HTTP client that adds `Authorization: Bearer <token>` to every request.
///
/// The token comes from [tokenProvider], which the platform SDK answers cheaply when it has a valid one. A
/// token is reused for [maxAge] (Google access tokens live about an hour) and dropped as soon as a request is
/// answered with 401. That request is retried once with a fresh token, so a token that expired or was dropped
/// early does not end the session; only a second 401 does.
class BearerClient extends http.BaseClient {
  BearerClient(
    this.tokenProvider, {
    http.Client? inner,
    this.maxAge = const Duration(minutes: 30),
    DateTime Function()? clock,
  }) : _inner = inner ?? http.Client(),
       _clock = clock ?? DateTime.now;

  final Future<String> Function() tokenProvider;
  final Duration maxAge;
  final http.Client _inner;
  final DateTime Function() _clock;

  String? _token;
  DateTime? _fetchedAt;
  Future<String>? _fetching;

  Future<String> _currentToken({bool refresh = false}) async {
    final at = _fetchedAt;
    final fresh = !refresh && _token != null && at != null && _clock().difference(at) < maxAge;
    if (fresh) return _token!;
    // Requests that arrive while a token is being fetched wait for that fetch instead of starting their own.
    final fetch = _fetching ??= tokenProvider().then((t) {
      _token = t;
      _fetchedAt = _clock();
      return t;
    });
    try {
      return await fetch;
    } finally {
      _fetching = null;
    }
  }

  Future<http.StreamedResponse> _sendWithToken(http.BaseRequest request, String token) {
    request.headers['Authorization'] = 'Bearer $token';
    return _inner.send(request);
  }

  /// A copy of [request] that can be sent again: a finalized [http.Request] refuses new headers, and a
  /// streamed body cannot be replayed.
  http.Request? _copyOf(http.BaseRequest request) {
    if (request is! http.Request) return null;
    return http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _sendWithToken(request, await _currentToken());
    if (response.statusCode != 401) return response;
    _token = null;
    final copy = _copyOf(request);
    if (copy == null) return response;
    await response.stream.drain<void>();
    final retry = await _sendWithToken(copy, await _currentToken(refresh: true));
    if (retry.statusCode == 401) _token = null;
    return retry;
  }

  @override
  void close() => _inner.close();
}
