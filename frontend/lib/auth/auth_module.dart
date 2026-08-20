import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/module.dart';
import '../core/network/api_client.dart';
import '../core/transactor.dart';
import '../database/app_database.dart';
import '../settings/domain/settings_service.dart';
import '../sync/domain/record_gateway.dart';
import 'data/auth_api_client.dart';
import 'data/device_name_repository.dart';
import 'data/session_store.dart';
import 'domain/account_keys_service.dart';
import 'domain/auth_service.dart';
import 'domain/device_name_service.dart';
import 'domain/devices_record_handler.dart';
import 'domain/keyring_vault.dart';
import 'domain/passphrase_service.dart';

/// Builds an [ApiClient] carrying [token], which reports a refusal of that
/// token by calling [onSessionRejected] with it.
///
/// Injected so a test can supply the transport without also having to
/// re-supply the hook, which is the thing under test.
typedef AuthenticatedApiClientFactory =
    ApiClient Function(
      Uri baseUrl,
      String token,
      Future<void> Function(String rejectedToken) onSessionRejected,
    );

/// The auth feature, as one thing (`doc/adr/0022-features-are-modules.md`).
///
/// It owns the one reaction to a refused token. Every client it hands out
/// carries the hook that turns a 401 into
/// [AuthService.signOutAfterRevocation], so a rejected session is raised
/// once, at the API boundary, and reaches the rest of the app only as
/// [AuthService.session] going null — the transition the sign-in gate and
/// `SyncModule` are already built on. No screen has a revocation code path,
/// and none can acquire one by forgetting to look.
///
/// Like the sync stack, an authenticated client cannot exist before someone
/// signs in: it needs a server address and a token. So the module follows
/// the authentication state, building [accountApi] when a session arrives
/// and closing it when the session goes or changes.
///
/// [deviceNameService] is the exception to all of that: what the account's
/// devices are called is content, stored locally and synced like a note, so
/// it is built once and does not follow the session. It lives here because
/// naming a device is only ever done from this feature's screen.
///
/// [passphraseService] is built here for the opposite reason to
/// [AuthService]: rewrapping the keyring is an ordinary authenticated call
/// made long after enrolment, so it belongs behind the client that reports a
/// refused token rather than behind the hookless one enrolment uses.
/// [accountKeysService] is here for the same reason, and [keysMissing] is
/// the one piece of account state this module publishes: it is read once when
/// a session arrives rather than by the surfaces that show it, so neither the
/// notes list nor the account screen polls for it.
class AuthModule implements Module {
  AuthModule({
    required AuthService authService,
    required AppDatabase database,
    required RecordGateway recordGateway,
    required Transactor transactor,
    required SettingsService settingsService,
    required KeyringVault keyringVault,
    AuthenticatedApiClientFactory? createApiClient,
    Logger? logger,
  }) : _authService = authService,
       _logger = logger ?? Logger('AuthModule'),
       deviceNameService = DeviceNameService(
         repository: DeviceNameRepository(database),
         gateway: recordGateway,
         transactor: transactor,
       ),
       _createApiClient = createApiClient ?? _httpApiClient {
    passphraseService = PassphraseService(
      vault: keyringVault,
      keyring: () => _authService.keyring,
      accountApi: () => _accountApi,
    );
    accountKeysService = AccountKeysService(
      vault: keyringVault,
      keyring: () => _authService.keyring,
      accountApi: () => _accountApi,
    );
    final handler = DevicesRecordHandler(settings: settingsService);
    recordGateway.register(handler);
    _unbind = handler.bind(
      apply: (recordId, payload) => deviceNameService.applyRemote(payload),
      assemble: (_) async => deviceNameService.snapshot(),
    );
    _authService.session.addListener(_onSessionChanged);
    // With whatever it already holds: `main.dart` restores a session before
    // `runApp`, so a returning user must not wait for a transition that
    // already happened.
    _onSessionChanged();
  }

  final AuthService _authService;

  /// What the account's devices are called — storage-backed, and therefore
  /// the one part of this module that outlives the session rather than being
  /// rebuilt with it.
  final DeviceNameService deviceNameService;

  /// Setting, changing and removing the account's passphrase.
  ///
  /// It reads the session's client per call rather than being rebuilt with
  /// it, so it survives a re-enrolment the way the screens above it do.
  late final PassphraseService passphraseService;

  /// Whether the server has lost this account's keys, and putting them back.
  late final AccountKeysService accountKeysService;

  final ValueNotifier<bool> _keysMissing = ValueNotifier<bool>(false);

  /// Whether the account's keys are gone from the server and this device
  /// still holds them.
  ///
  /// The shape `SyncModule.updateRequired` has, and for the same reason: two
  /// surfaces show one fact, so the fact is published once and neither of
  /// them fetches it. It starts false and stays false until a session says
  /// otherwise, so nothing flashes into view on a launch that is fine.
  ValueListenable<bool> get keysMissing => _keysMissing;

  final AuthenticatedApiClientFactory _createApiClient;
  final Logger _logger;

  /// What the devices binding undoes.
  late final void Function() _unbind;

  ApiClient? _client;
  AccountApiClient? _accountApi;

  /// The token the current client was built for, or null while signed out.
  String? _activeToken;

  bool _disposed = false;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<AuthService>.value(value: _authService),
    Provider<DeviceNameService>.value(value: deviceNameService),
    Provider<PassphraseService>.value(value: passphraseService),
    Provider<AuthModule>.value(value: this),
  ];

  /// Puts the account's keys back, and takes the offer down.
  ///
  /// Both outcomes clear the flag: another device having got there first is
  /// still the account holding keys again, so leaving the banner up would be
  /// showing a state that is no longer true.
  Future<KeyRestoration> restoreAccountKeys() async {
    final outcome = await accountKeysService.restoreFromThisDevice();
    _publishKeysMissing(false);
    return outcome;
  }

  /// The devices-and-keys API for the current session, or null when this
  /// device is signed out.
  ///
  /// Read it per call rather than holding it: a screen that captured one
  /// would go on using a client built for a session that has ended. Null
  /// means the session has just gone, in which case the sign-in gate is
  /// already replacing whatever is asking.
  AccountApiClient? get accountApi => _accountApi;

  /// An [ApiClient] for [baseUrl] carrying [token], which reports that token
  /// being refused.
  ///
  /// The single place in `lib/` where that hook is installed. `SyncModule`
  /// takes this as its client factory, which is what makes "raised once"
  /// literal rather than a convention every construction site has to keep.
  ApiClient authenticatedClient(Uri baseUrl, String token) =>
      _createApiClient(baseUrl, token, _onTokenRejected);

  /// Ends the session the server refused, and only that one.
  ///
  /// A reply can outlive the session that sent it. A request still in
  /// flight while the user enrols again comes back rejecting the *previous*
  /// token, and acting on it would sign out the session they just created.
  /// Comparing tokens is what makes the boundary safe to fire from anywhere
  /// without the caller knowing whether its stack is still current.
  Future<void> _onTokenRejected(String rejectedToken) async {
    if (rejectedToken != _authService.session.value?.token) return;
    await _authService.signOutAfterRevocation();
  }

  @override
  void dispose() {
    _disposed = true;
    _unbind();
    _authService.session.removeListener(_onSessionChanged);
    _keysMissing.dispose();
    _release();
  }

  /// Rebuilds the account client when the session this device is signed in
  /// as changes, and only then.
  void _onSessionChanged() {
    final session = _authService.session.value;
    if (session?.token == _activeToken) return;
    _activeToken = session?.token;

    // Always released first, even on a swap: a re-enrolment is exactly the
    // case where reusing a client pointed at the previous session would be
    // silent and wrong.
    _release();
    if (session == null) return;
    _assemble(session);
    unawaited(_checkAccountKeys());
  }

  /// Asks once, on the session that just arrived, whether the account still
  /// has keys on the server.
  ///
  /// Unawaited, and any failure leaves the flag down. A device that cannot
  /// reach the server knows nothing about the account's keys, and guessing
  /// "missing" from a timeout would put a repair in front of someone whose
  /// account is perfectly fine. The next session start asks again.
  ///
  /// It catches everything rather than [ApiException] alone: this runs
  /// detached from any caller, so an answer the client could not parse would
  /// otherwise surface as an unhandled error in whatever zone the session
  /// changed in. Logged rather than swallowed, because a server answering
  /// this endpoint with something unreadable is worth knowing about.
  Future<void> _checkAccountKeys() async {
    try {
      final missing = await accountKeysService.keysMissing();
      // The session may have gone or changed while this was in flight, in
      // which case the answer is about an account this device is no longer
      // signed in as.
      if (_authService.session.value?.token != _activeToken) return;
      _publishKeysMissing(missing);
    } on Object catch (error) {
      _logger.fine('could not read whether the account has keys: $error');
      _publishKeysMissing(false);
    }
  }

  /// Publishes what the account's key state turned out to be, unless this
  /// module is gone.
  ///
  /// Every write to the flag arrives after an await, and a rebuilt app or a
  /// closing test disposes the module in that gap — so the answer would land
  /// on a notifier that has already been torn down.
  void _publishKeysMissing(bool missing) {
    if (_disposed) return;
    _keysMissing.value = missing;
  }

  void _assemble(Session session) {
    final client = authenticatedClient(session.serverUrl, session.token);
    _client = client;
    _accountApi = AccountApiClient(client);
  }

  void _release() {
    _client?.close();
    _client = null;
    _accountApi = null;
  }
}

ApiClient _httpApiClient(
  Uri baseUrl,
  String token,
  Future<void> Function(String rejectedToken) onSessionRejected,
) => ApiClient.authenticated(
  baseUrl: baseUrl,
  token: token,
  onSessionRejected: onSessionRejected,
);
