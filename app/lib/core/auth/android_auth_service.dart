import 'package:google_sign_in/google_sign_in.dart';

import 'auth_service.dart';
import 'bearer_client.dart';
import 'credential_store.dart';
import 'oauth_config.dart';

/// Android sign-in: Google Sign-In (Credential Manager) for the interactive sign-in, and the authorization client
/// for access tokens with the `drive.file` scope. The platform keeps the account and its grant across restarts, so a
/// restart only needs a token from the authorization client, never an account lookup (One Tap), which depends on
/// the Google account state of the device and can come back empty. The email is kept for the account menu.
class AndroidAuthService implements AuthService {
  AndroidAuthService({
    required this.config,
    GoogleSignIn? googleSignIn,
    CredentialStore? store,
  }) : _google = googleSignIn ?? GoogleSignIn.instance,
       _store = store ?? SecureCredentialStore();

  final OAuthConfig config;
  final GoogleSignIn _google;
  final CredentialStore _store;
  Future<void>? _initialized;

  Future<void> _init() => _initialized ??= _google.initialize(
    serverClientId: config.hasWebClient ? config.webClientId : null,
  );

  AuthSession _sessionFor(GoogleSignInAuthorizationClient authzClient, {String? email}) => AuthSession(
    email: email,
    // Access tokens last about an hour and the SDK has no refresh token to give us, so ask it again, silently,
    // whenever the client needs a token. If the user revoked access this fails and the sync reports it.
    client: BearerClient(() async {
      final authz = await authzClient.authorizationForScopes([kDriveFileScope]);
      if (authz == null) throw AuthException('Google access was revoked or expired. Please sign in again.');
      return authz.accessToken;
    }),
  );

  @override
  Future<AuthSession?> restore() async {
    await _init();
    try {
      final authzClient = _google.authorizationClient;
      final authz = await authzClient.authorizationForScopes([kDriveFileScope]);
      if (authz == null) return null;
      return _sessionFor(authzClient, email: await _store.read());
    } on GoogleSignInException {
      return null;
    }
  }

  /// A client for a background job: no screen, so no sign-in prompt. Same silent token as [restore].
  Future<AuthSession?> restoreWithoutUi() async {
    await _init();
    try {
      final authzClient = _google.authorizationClient;
      final authz = await authzClient.authorizationForScopes([kDriveFileScope]);
      if (authz == null) return null;
      return _sessionFor(authzClient, email: await _store.read());
    } on GoogleSignInException {
      return null;
    }
  }

  @override
  Future<AuthSession> signIn() async {
    await _init();
    try {
      final account = await _google.authenticate(scopeHint: [kDriveFileScope]);
      await account.authorizationClient.authorizeScopes([kDriveFileScope]);
      await _store.write(account.email);
      return _sessionFor(account.authorizationClient, email: account.email);
    } on GoogleSignInException catch (e) {
      throw AuthException(switch (e.code) {
        GoogleSignInExceptionCode.canceled => 'Sign-in was cancelled.',
        _ => 'Google sign-in failed (${e.code.name}): ${e.description ?? 'no details'}',
      });
    }
  }

  @override
  Future<void> signOut() async {
    await _init();
    await _google.signOut();
    await _store.delete();
  }
}
