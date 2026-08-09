import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../auth/data/session_store.dart';
import '../auth/domain/keyring.dart';
import '../core/crypto/crypto_suite.dart';
import '../core/module.dart';
import '../core/network/api_client.dart';
import '../settings/data/settings_repository.dart';
import 'data/sync_api_client.dart';
import 'data/sync_repository.dart';
import 'domain/http_sync_transport.dart';
import 'domain/sync_activation.dart';
import 'domain/sync_codec.dart';
import 'domain/sync_engine.dart';
import 'domain/sync_outcome.dart';
import 'domain/sync_scheduler.dart';

/// The sync feature, as one thing (`doc/adr/0022-features-are-modules.md`).
///
/// It is the only place the per-session sync stack is assembled, and the
/// only place sync names what it needs from elsewhere. Its stack cannot
/// exist before someone signs in — the `ApiClient` needs a server address
/// and the codec needs the account's keys — so the module also follows the
/// authentication state: it assembles when a session and a keyring exist,
/// releases when either goes, and publishes what each attempt did.
///
/// [syncNow] is the only way to ask for a flush. `SyncEngine` deliberately
/// does not go on the provider context: a caller reaching it directly walks
/// around the scheduler's in-flight guard, which is what made the guard
/// worth owning in the first place.
class SyncModule implements Module {
  SyncModule({
    required ValueListenable<Session?> session,
    required Keyring? Function() keyring,
    required CryptoSuite cryptoSuite,
    required SyncRepository syncRepository,
    required SettingsRepository settingsRepository,
    required ApiClient Function(Uri baseUrl, String token) createApiClient,
    Duration interval = const Duration(seconds: 5),
    Logger? logger,
  }) : _session = session,
       _keyring = keyring,
       _cryptoSuite = cryptoSuite,
       _syncRepository = syncRepository,
       _settingsRepository = settingsRepository,
       _createApiClient = createApiClient {
    _scheduler = SyncScheduler(
      activation: _activations.stream,
      interval: interval,
      logger: logger,
    );
    _session.addListener(_onSessionChanged);
    // With whatever it already holds: `main.dart` restores a session before
    // `runApp`, so a returning user must not wait for a transition that
    // already happened.
    _onSessionChanged();
  }

  final ValueListenable<Session?> _session;
  final Keyring? Function() _keyring;
  final CryptoSuite _cryptoSuite;
  final SyncRepository _syncRepository;
  final SettingsRepository _settingsRepository;

  /// Required, and deliberately: the client it builds carries the session's
  /// token and the hook that reports it being refused
  /// (`AuthModule.authenticatedClient`), and a default would let a caller
  /// assemble an authenticated stack that silently does neither.
  final ApiClient Function(Uri baseUrl, String token) _createApiClient;

  /// Single-subscription on purpose. The scheduler is its only subscriber
  /// and subscribes in its own constructor, so an activation emitted before
  /// then is buffered rather than dropped — which a broadcast stream would
  /// do silently.
  final StreamController<SyncActivation> _activations =
      StreamController<SyncActivation>();

  late final SyncScheduler _scheduler;

  /// The token the current stack was built for, or null while suspended.
  /// The same identity the sign-in gate keys its widget on.
  String? _activeToken;

  Future<void>? _teardown;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<SyncModule>.value(value: this),
  ];

  /// What each flush attempt did — the periodic ones and the requested ones
  /// alike. Broadcast and without replay; `F001`'s indicator reads this.
  Stream<SyncOutcome> get outcomes => _scheduler.outcomes;

  /// Asks for a flush now, joining one already in flight rather than
  /// starting a second.
  ///
  /// Returns what that flush did. It does not throw: a request arriving
  /// with no session comes back as [SyncSkipped], because asking a
  /// signed-out app to sync is a state, not a failure.
  ///
  /// It answers for the activation the scheduler has *received*, and the
  /// link between the two is a stream. A request made in the same turn of
  /// the event loop as a sign-in is therefore one event early and reports
  /// [SyncSkipReason.suspended]; real callers are button presses, which are
  /// frames later, and the periodic loop covers the gap regardless.
  Future<SyncOutcome> syncNow() => _scheduler.syncNow();

  /// Completes once the scheduler has stopped and the last stack is
  /// released.
  ///
  /// [dispose] cannot return this — [Module.dispose] is `void` so that
  /// tearing a feature down never blocks the widget tree — but a test needs
  /// something to await. Null until [dispose] has been called.
  @visibleForTesting
  Future<void>? get teardown => _teardown;

  @override
  void dispose() {
    _session.removeListener(_onSessionChanged);
    _teardown ??= _tearDown();
  }

  Future<void> _tearDown() async {
    // Closed *before* the scheduler is disposed, and awaited: `close()`
    // completes only once every activation has been delivered. Tearing the
    // scheduler down first would let it cancel its subscription while an
    // activation was still buffered, and the stack inside that activation
    // is one only the scheduler ever releases -- so its `ApiClient` would
    // stay open with nothing left holding a reference to it.
    await _activations.close();
    await _scheduler.dispose();
  }

  /// Rebuilds the stack when the session this device is signed in as
  /// changes, and only then.
  void _onSessionChanged() {
    final session = _session.value;
    final keyring = _keyring();
    // Both, because a device holding one without the other can neither read
    // what it pulls nor seal what it writes
    // (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
    final token = session == null || keyring == null ? null : session.token;
    if (token == _activeToken) return;
    _activeToken = token;

    // Always suspend first, even on a swap: the scheduler releases the old
    // stack before it may touch the new one, and a re-enrolment is exactly
    // the case where reusing a client pointed at the previous session would
    // be silent and wrong.
    _activations.add(const SyncSuspended());
    if (session == null || keyring == null) return;
    _activations.add(_assemble(session, keyring));
  }

  /// The stack for one session, built around a client that carries that
  /// session's token.
  ///
  /// The token is fixed here rather than read per call. It used to be a
  /// callback so a re-login could swap it without rebuilding the stack, but
  /// [_onSessionChanged] is keyed on the token and rebuilds anyway, so the
  /// indirection bought nothing and cost a "what if there is no token now"
  /// case in the middle of a flush.
  SyncActive _assemble(Session session, Keyring keyring) {
    final apiClient = _createApiClient(session.serverUrl, session.token);
    return SyncActive(
      engine: SyncEngine(
        syncRepository: _syncRepository,
        settingsRepository: _settingsRepository,
        transport: HttpSyncTransport(
          apiClient: SyncApiClient(apiClient),
          codec: Aead1SyncCodec(suite: _cryptoSuite, keyring: keyring),
        ),
      ),
      release: () async => apiClient.close(),
    );
  }
}
