import 'package:flutter/foundation.dart';

import '../../core/network/api_client.dart';
import '../data/auth_api_client.dart';
import '../data/dto/auth_dtos.dart';
import '../data/keyring_store.dart';
import '../data/session_store.dart';
import 'key_material.dart';
import 'keyring.dart';
import 'keyring_vault.dart';
import 'local_account_data.dart';

/// Enrolling this device, signing it out, and remembering which it is.
///
/// Holds the current [Session] as a [ValueListenable] so the widget tree can
/// react to enrolling or signing out without a separate state-management
/// layer for what is a single value.
///
/// It also owns the account's [Keyring], because the two arrive together: a
/// device that has a token but no keys can neither read what it pulls nor
/// seal what it writes, so enrolment is not finished until both exist
/// (`doc/encryption.md`).
class AuthService {
  AuthService({
    required SessionStore sessionStore,
    required KeyringStore keyringStore,
    required KeyringVault keyringVault,
    required LocalAccountData localAccountData,
    required String deviceId,
    AuthApiClient Function(Uri serverUrl)? authApiClientFactory,
    AccountApiClient Function(Uri serverUrl, String token)?
    accountApiClientFactory,
  }) : _sessionStore = sessionStore,
       _keyringStore = keyringStore,
       _keyringVault = keyringVault,
       _localAccountData = localAccountData,
       _deviceId = deviceId,
       _authApiClientFactory =
           authApiClientFactory ??
           ((serverUrl) =>
               AuthApiClient(ApiClient.anonymous(baseUrl: serverUrl))),
       // No revocation hook, and it cannot need one: this client exists for
       // the few calls between a token being issued and a session existing,
       // so there is nothing yet for a refusal to end. `enrol` fails whole
       // instead, leaving the device signed out as it already was.
       _accountApiClientFactory =
           accountApiClientFactory ??
           ((serverUrl, token) => AccountApiClient(
             ApiClient.authenticated(baseUrl: serverUrl, token: token),
           ));

  final SessionStore _sessionStore;
  final KeyringStore _keyringStore;
  final KeyringVault _keyringVault;
  final LocalAccountData _localAccountData;
  final String _deviceId;
  final AuthApiClient Function(Uri serverUrl) _authApiClientFactory;
  final AccountApiClient Function(Uri serverUrl, String token)
  _accountApiClientFactory;

  /// This installation's id, which names the device rather than the account
  /// and therefore survives signing out (`AppDatabase.clearAccountData`).
  ///
  /// Readable because two features need it and only one may mint it: this
  /// service sends it when enrolling, and device names are keyed on it.
  String get deviceId => _deviceId;

  final ValueNotifier<Session?> _session = ValueNotifier<Session?>(null);

  Keyring? _keyring;

  /// The enrolled session, or null when this device is signed out.
  ///
  /// Three things react to it: the widget tree, which swaps between the
  /// gate and the app; `SyncModule`, which builds and releases the sync
  /// stack on it; and `AuthModule`, which does the same for the session's
  /// authenticated clients. The latter two are why this is worth more than
  /// a getter — a session ending has to *reach* them, not merely be
  /// discoverable by them.
  ///
  /// It is also the whole of what a revocation does. The API boundary turns
  /// a refused token into [signOutAfterRevocation], and everything that has
  /// to happen next follows from this value going null.
  ValueListenable<Session?> get session => _session;

  String? get token => _session.value?.token;

  /// The account's keys, or null when this device holds none.
  ///
  /// Null with a live session is treated as not enrolled: `app.dart` shows
  /// the login gate rather than starting a sync stack that could neither
  /// read nor write records. It arises only when the keychain lost the
  /// keyring, and the recovery kit is the way back.
  ///
  /// Deliberately a plain getter and not observable, which is sound only
  /// because it changes alongside [session] today and so is read whenever
  /// that fires. `F031` drops the keyring on its own while keeping the
  /// session, and will have to make this a [ValueListenable] then.
  Keyring? get keyring => _keyring;

  /// Restores a session persisted by a previous launch.
  ///
  /// The two are read separately because they are stored separately, so
  /// either can come back without the other. Deciding what a half-restored
  /// device may do is the gate's job in `app.dart`, not this method's.
  Future<Session?> restore() async {
    final restored = await _sessionStore.read();
    _keyring = await _keyringStore.read();
    _session.value = restored;
    return restored;
  }

  /// Asks a server what it is, before anyone types a secret into it.
  Future<ServerInfoDto> serverInfo(Uri serverUrl) =>
      _authApiClientFactory(serverUrl).serverInfo();

  /// Creates an account on [serverUrl] and enrols this device into it.
  ///
  /// Returns the account's first API key, which exists nowhere else: the
  /// caller has to show it to the user, because nothing can retrieve it
  /// again.
  ///
  /// Nothing is prompted for. The account's keys are generated here rather
  /// than demanded from the user, which is what keeps a first run to "open the
  /// app and write a note"
  /// (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
  Future<String> createAccount(Uri serverUrl) async {
    final created = await _authApiClientFactory(serverUrl).createAccount();
    await enrol(serverUrl: serverUrl, apiKey: created.apiKey);
    return created.apiKey;
  }

  /// Exchanges [apiKey] for this device's token, unlocks the account's keys,
  /// and starts a session.
  ///
  /// [secret] is the user's recovery code or passphrase. It is needed only
  /// when the account already has key material — a brand new account has
  /// none, and this generates it instead.
  ///
  /// What the local database already holds is reconciled first, which is
  /// where a different account's data is wiped and where a device rejoining
  /// the account it was signed out of gives up its pull position — see
  /// [_reconcileLocalData].
  ///
  /// Throws [ApiException] if the key is refused, and [UnlockFailure] if the
  /// account's keys exist but [secret] does not open them. Neither leaves a
  /// session behind: a device that cannot read the notes it would sync is not
  /// signed in.
  Future<void> enrol({
    required Uri serverUrl,
    required String apiKey,
    String? secret,
  }) async {
    final response = await _authApiClientFactory(
      serverUrl,
    ).enrol(apiKey: apiKey, deviceId: _deviceId);

    // Before the session, deliberately: an enrolment that cannot produce keys
    // must fail whole rather than leave a signed-in device that renders
    // nothing.
    final keyring = await _unlockOrCreateKeys(
      _accountApiClientFactory(serverUrl, response.token),
      secret,
    );

    await _reconcileLocalData(response.accountId);

    final session = Session(
      serverUrl: serverUrl,
      token: response.token,
      accountId: response.accountId,
    );
    await _keyringStore.write(keyring);
    await _sessionStore.write(session);
    _keyring = keyring;
    _session.value = session;
  }

  /// Settles what the data already in this database means for the account
  /// just enrolled into, and binds it to that account.
  ///
  /// Three cases, and they differ. A database bound to nobody is a first
  /// enrolment with nothing to reconcile. One bound to *another* account is
  /// wiped, which is what keeps one account's notes from surfacing under
  /// another; it runs here rather than at sign-out because sign-out is the
  /// path that does not always happen.
  ///
  /// One bound to *this* account means the device is rejoining an account it
  /// was signed out of, and only [enrol] can observe that — a restart goes
  /// through [restore] instead. Its pull position is no longer trustworthy:
  /// while the device was gone the server dropped its cursor, so tombstone
  /// collection stopped waiting for it and may have collected tombstones it
  /// never pulled (`doc/adr/0013-deletion-via-tombstone-and-purge.md`),
  /// leaving deleted notes on this device that nothing else would correct.
  /// Forgetting the position makes the next sync re-read the log from the
  /// start, which is idempotent.
  Future<void> _reconcileLocalData(String accountId) async {
    final localAccount = await _localAccountData.accountId();
    if (localAccount == accountId) {
      await _rejoinAfterSignOut();
    } else if (localAccount != null) {
      await _localAccountData.clear();
    }
    await _localAccountData.bindTo(accountId);
  }

  /// Asks for the log to be re-read from the start, unless doing so would
  /// rewind work this device has not delivered.
  ///
  /// Re-reading rewrites the tables a queued snapshot was assembled from, so
  /// a device carrying an undelivered edit would end up showing its last
  /// pushed version while the account holds the newer one it is about to
  /// push — the divergence
  /// `doc/adr/0027-fork-detection-and-resolution.md` describes, arriving
  /// from the inbound side. Keeping the position is the conservative half of
  /// that trade: the device stays behind on deletions instead of disagreeing
  /// with itself. `F012` reconciles the case properly and lifts this
  /// condition.
  Future<void> _rejoinAfterSignOut() async {
    if (await _localAccountData.hasUndeliveredChanges()) return;
    await _localAccountData.forgetPullPosition();
  }

  /// Signs out at the user's request, removing the local copy of everything.
  ///
  /// The data goes because leaving a readable replica behind on a device the
  /// user has just disconnected is the opposite of what they asked for. The
  /// caller is responsible for warning about unsynced changes first -- this
  /// deletes without asking.
  Future<void> signOut() async {
    await _localAccountData.clear();
    await _keyringStore.clear();
    await _sessionStore.clear();
    _keyring = null;
    _session.value = null;
  }

  /// Drops the session after the server rejected this device's token.
  ///
  /// Local data is deliberately kept. The user did not ask to sign out, and
  /// anything they wrote that never reached the server exists only here --
  /// deleting it would destroy the one copy. Enrolling again into the same
  /// account picks that work up, and re-reads the account's log to find out
  /// what changed meanwhile; enrolling into a different one wipes it. Both
  /// are decided in [_reconcileLocalData].
  ///
  /// The keyring stays for the same reason: it is the only thing that can
  /// still read that data.
  Future<void> signOutAfterRevocation() async {
    await _sessionStore.clear();
    _session.value = null;
  }

  /// Opens the account's keys, or mints them for an account that has none.
  ///
  /// Absent key material means nobody has ever enrolled this account with
  /// encryption, so this device adopts it by generating keys and uploading
  /// them. Records already in the log stay readable — they predate encryption
  /// and carry `enc: "none"` — and everything written from now on is sealed.
  ///
  /// The narrow race this leaves is two devices adopting one keyless account
  /// at the same time, where the later upload wins and the earlier device's
  /// new records become unreadable. It is not defended against, because it
  /// needs an account nobody has signed into since keys existed and two people
  /// joining it within one round trip.
  Future<Keyring> _unlockOrCreateKeys(
    AccountApiClient account,
    String? secret,
  ) async {
    final stored = await account.keyMaterial();
    if (stored == null) {
      final created = await _keyringVault.create();
      await account.storeKeyMaterial(created.material.encode());
      return created.keyring;
    }

    if (secret == null || secret.trim().isEmpty) {
      throw const UnlockFailure(
        'this account needs your recovery code or passphrase',
      );
    }
    return _keyringVault.unlock(
      material: KeyMaterial.decode(stored),
      secret: secret,
    );
  }

  void dispose() => _session.dispose();
}
