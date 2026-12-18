import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:sheettick/core/auth/android_auth_service.dart';
import 'package:sheettick/core/auth/credential_store.dart';
import 'package:sheettick/core/auth/oauth_config.dart';

class _MemoryStore implements CredentialStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async => this.value = value;
  @override
  Future<void> delete() async => value = null;
}

/// Answers only what [AndroidAuthService] asks: the silent scope authorization and, when scripted, the
/// account lookup. Unknown calls fail the test.
class _FakeGoogleSignIn extends GoogleSignInPlatform {
  int lightweightCalls = 0;
  int authenticateCalls = 0;
  int tokenCalls = 0;
  String? token;
  bool throwOnToken = false;

  @override
  Future<void> init(InitParameters params) async {}

  @override
  Future<AuthenticationResults?>? attemptLightweightAuthentication(
    AttemptLightweightAuthenticationParameters params,
  ) async {
    lightweightCalls++;
    return null;
  }

  @override
  Future<AuthenticationResults> authenticate(AuthenticateParameters params) async {
    authenticateCalls++;
    return AuthenticationResults(
      user: const GoogleSignInUserData(email: 'laurent@example.com', id: 'uid-1'),
      authenticationTokens: const AuthenticationTokenData(idToken: null),
    );
  }

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
    ClientAuthorizationTokensForScopesParameters params,
  ) async {
    tokenCalls++;
    if (throwOnToken) {
      throw GoogleSignInException(code: GoogleSignInExceptionCode.unknownError);
    }
    final t = token;
    return t == null ? null : ClientAuthorizationTokenData(accessToken: t);
  }

  @override
  Future<void> signOut(SignOutParams params) async {}

  @override
  Future<void> disconnect(DisconnectParams params) async {}

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  bool supportsAuthenticate() => true;

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
    ServerAuthorizationTokensForScopesParameters params,
  ) async => null;
}

void main() {
  late _FakeGoogleSignIn fake;
  late _MemoryStore store;

  setUp(() {
    fake = _FakeGoogleSignIn();
    GoogleSignInPlatform.instance = fake;
    store = _MemoryStore();
  });

  AndroidAuthService service() => AndroidAuthService(config: const OAuthConfig(), store: store);

  test('restore uses the silent authorization client, never the One Tap account lookup', () async {
    fake.token = 'access-1';
    store.value = 'laurent@example.com';
    final session = await service().restore();
    expect(session, isNotNull);
    expect(session!.email, 'laurent@example.com');
    expect(fake.lightweightCalls, 0);
    expect(fake.tokenCalls, 1);
  });

  test('restore is null when the authorization client has no token (grant revoked)', () async {
    fake.token = null;
    store.value = 'laurent@example.com';
    expect(await service().restore(), isNull);
    expect(fake.lightweightCalls, 0);
  });

  test('restore is null instead of throwing when the authorization client fails', () async {
    fake.throwOnToken = true;
    expect(await service().restore(), isNull);
  });

  test('signIn keeps the account for later restores and signOut forgets it', () async {
    fake.token = 'access-1';
    final s = service();
    final session = await s.signIn();
    expect(session.email, 'laurent@example.com');
    expect(store.value, 'laurent@example.com');
    await s.signOut();
    expect(store.value, isNull);
  });
}
