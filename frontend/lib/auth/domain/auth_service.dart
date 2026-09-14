import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import '../data/auth_api_client.dart';
import '../data/dto/auth_dtos.dart';
import '../data/keyring_store.dart';
import '../data/session_store.dart';
import 'account_data_writer.dart';
import 'key_material.dart';
import 'keyring.dart';
import 'keyring_vault.dart';
import 'local_account_data.dart';

/// The server's refusal to let an account that has written be adopted.
///
/// Named because two layers branch on it and neither should carry the string:
/// enrolment stops on it, and the sign-in gate turns it into the one sentence
/// that says what is wrong (`doc/recovery.md`).
const String accountHasRecords = 'account_has_records';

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
    Logger? logger,
  }) : _sessionStore = sessionStore,
       _keyringStore = keyringStore,
       _keyringVault = keyringVault,
       _localAccountData = localAccountData,
       _deviceId = deviceId,
       _logger = logger ?? Logger('AuthService'),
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
  final Logger _logger;
  final AuthApiClient Function(Uri serverUrl) _authApiClientFactory;
  final AccountApiClient Function(Uri serverUrl, String token)
  _accountApiClientFactory;

  final ValueNotifier<Session?> _session = ValueNotifier<Session?>(null);

  /// What writes the account's data, in the order it was registered.
  final List<AccountDataWriter> _writers = [];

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

  /// Registers [writer] to be settled and stopped by signing out, after
  /// every writer registered before it. Returns what removes it again.
  ///
  /// A registration rather than a constructor argument, because this
  /// service is built and restored in `main.dart` before any feature that
  /// writes exists.
  void Function() addAccountDataWriter(AccountDataWriter writer) {
    _writers.add(writer);
    return () => _writers.remove(writer);
  }

  /// Settles every registered writer, in registration order, and stops,
  /// clears and signs out nothing.
  ///
  /// For the caller about to count what signing out would lose: once this
  /// completes, what was under way is written and is in that count. Throws
  /// what a writer's settle threw, and the writers after it are not
  /// settled.
  Future<void> settleAccountDataWriters() async {
    for (final writer in List.of(_writers)) {
      await writer.settle();
    }
  }

  /// Restores a session persisted by a previous launch.
  ///
  /// The two are read separately because they are stored separately, so
  /// either can come back without the other. Deciding what a half-restored
  /// device may do is the gate's job in `app.dart`, not this method's.
  ///
  /// **A database bound to no account is bound to the restored session's**
  /// before anything can sync into it. A process killed after a sign-out
  /// emptied the database and before it dropped the session comes back
  /// exactly so, and pulls the account again; left unbound, a later
  /// revocation and enrolment into the same account would read as a first
  /// enrolment and wipe the work [signOutAfterRevocation] keeps on purpose.
  /// A database bound to another account is left alone: reconciling that is
  /// enrolment's, and a restart does not enrol.
  Future<Session?> restore() async {
    final restored = await _sessionStore.read();
    _keyring = await _keyringStore.read();
    if (restored != null) await _bindIfUnbound(restored.accountId);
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
    final keyring = await _unlockOrAdoptKeys(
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
  /// Two cases. A database bound to *this* account is kept; anything else is
  /// wiped, which is what keeps one account's notes from surfacing under
  /// another. It runs here rather than at sign-out because sign-out is the
  /// path that does not always happen.
  ///
  /// **Bound to nobody is wiped too**, although a first enrolment has
  /// nothing to wipe. An unbound database holding rows is one something
  /// wrote into after it was emptied — a writer that outran a sign-out, or
  /// anything else that left rows with no binding — and nothing says whose
  /// they are. Every path that leaves a device signed in binds it: enrolment
  /// here, a restart in [restore], and a sign-out that failed.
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
    } else {
      await _localAccountData.clear();
    }
    await _localAccountData.bindTo(accountId);
  }

  /// Binds the database to [accountId] unless it is already bound.
  Future<void> _bindIfUnbound(String accountId) async {
    if (await _localAccountData.accountId() != null) return;
    await _localAccountData.bindTo(accountId);
  }

  /// Asks for the log to be re-read from the start, and says so when this
  /// device is coming back with work the account never received.
  ///
  /// The position goes either way. What undelivered work adds is a
  /// reconciliation: those edits may be for notes the account deleted while
  /// this device was gone, and pushing one under its old id would quietly
  /// undo the delete, so they are filtered against the fresh read of the log
  /// before anything goes out
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). Sync runs that
  /// pass and clears the mark; enrolment only records that it is owed.
  Future<void> _rejoinAfterSignOut() async {
    if (await _localAccountData.hasUndeliveredChanges()) {
      await _localAccountData.markRejoinReconciliation();
    }
    await _localAccountData.forgetPullPosition();
  }

  /// Signs out at the user's request, removing the local copy of everything.
  ///
  /// The data goes because leaving a readable replica behind on a device the
  /// user has just disconnected is the opposite of what they asked for. The
  /// caller is responsible for warning about unsynced changes first -- this
  /// deletes without asking. [settleAccountDataWriters] is what makes that
  /// warning complete.
  ///
  /// **Stop every writer, clear, then drop the session**, and the order is
  /// the point. A writer still running when the database empties writes the
  /// account back into it, and a change of session — what suspends sync —
  /// can only come after the clear. Dropping the session first instead would
  /// leave a process killed in between signed out with a readable copy; this
  /// way a kill during the stop leaves everything as it was, and a kill after
  /// the clear restarts signed in over an empty database that pulls again.
  ///
  /// Throws what a writer's stop or a clear threw, and then the device is
  /// still signed in: the session stays, every writer that was stopped is
  /// resumed, and the database is bound to the session's account again if
  /// the clear got as far as removing the binding. A clear that failed after
  /// the database was emptied leaves an empty database that pulls again.
  Future<void> signOut() async {
    final stopped = await _stopWriters();
    try {
      await _localAccountData.clear();
      await _keyringStore.clear();
      await _sessionStore.clear();
    } on Object {
      await _stayBehindFailedSignOut(stopped);
      rethrow;
    }
    _keyring = null;
    _session.value = null;
  }

  /// Stops every writer in registration order, and answers with them.
  ///
  /// A stop that throws resumes the writers stopped before it, and itself,
  /// and rethrows: a signed-in device never stays with a writer stopped.
  Future<List<AccountDataWriter>> _stopWriters() async {
    final stopped = <AccountDataWriter>[];
    try {
      for (final writer in List.of(_writers)) {
        stopped.add(writer);
        await writer.stop();
      }
    } on Object {
      await _resume(stopped);
      rethrow;
    }
    return stopped;
  }

  /// Leaves the device signed in after a clear failed: bound to the
  /// session's account, and writing again.
  ///
  /// Never throws. What the caller rethrows is the clear's failure, which is
  /// the one that says why the device is still signed in; a failure here is
  /// logged beside it and does not replace it.
  Future<void> _stayBehindFailedSignOut(List<AccountDataWriter> stopped) async {
    try {
      final session = _session.value;
      if (session != null) await _bindIfUnbound(session.accountId);
    } on Object catch (error, stackTrace) {
      _logger.severe(
        'a sign-out that did not finish could not bind the database to the '
        'account it stays signed in to',
        error,
        stackTrace,
      );
    }
    await _resume(stopped);
  }

  /// Resumes [writers] in the reverse of the order they were stopped in.
  ///
  /// **Each on its own, and never throws.** A resume that fails is logged
  /// and the rest are resumed anyway: one writer left stopped is a signed-in
  /// device that no longer syncs or saves, and its failure must not stand in
  /// for the one that made the sign-out fail.
  Future<void> _resume(List<AccountDataWriter> writers) async {
    for (final writer in writers.reversed) {
      try {
        await writer.resume();
      } on Object catch (error, stackTrace) {
        _logger.severe(
          'a writer could not resume after a sign-out that did not finish',
          error,
          stackTrace,
        );
      }
    }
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

  /// Opens the account's keys, or adopts an account that has none.
  Future<Keyring> _unlockOrAdoptKeys(
    AccountApiClient account,
    String? secret,
  ) async {
    final stored = await account.keyMaterial();
    if (stored == null) return _adopt(account, secret);
    return _open(material: stored, secret: secret);
  }

  /// Claims a keyless account by generating its keys.
  ///
  /// Absent key material means nobody has ever enrolled this account with
  /// encryption, which the server confirms by letting the upload through: it
  /// refuses adoption of an account that has written to its log, because
  /// fresh keys would open none of what is already stored.
  ///
  /// **The upload is a create, and any failure of it is settled by reading.**
  /// The server stores an account's first key material once and refuses a
  /// second one, so two devices adopting inside a single round trip cannot
  /// both win; the loser opens what the winner stored rather than overwriting
  /// keys the winner is already sealing records with. The same branch settles
  /// an upload whose answer was lost, which is why it is one branch and not
  /// two: what came back is either the winner's material or our own.
  ///
  /// What stays lost is an adoption that cannot complete even the re-read —
  /// offline throughout, or killed mid-upload. It costs an empty account,
  /// since adoption only ever runs where nothing is sealed yet, and the user
  /// starts again.
  /// **`account_has_records` is the one refusal that is not settled by
  /// reading.** It says the account's key material is gone from a server that
  /// still holds its records, so there is nothing to re-read and nothing this
  /// device can offer: only a device that still holds the account's keyring
  /// can put it back (`doc/recovery.md`). Enrolment fails whole, leaving no
  /// session and no stored keyring, and the message says what has to happen.
  Future<Keyring> _adopt(AccountApiClient account, String? secret) async {
    final created = await _keyringVault.create();
    try {
      await account.createKeyMaterial(created.material.encode());
      return created.keyring;
    } on ApiException catch (refused) {
      if (refused.error == accountHasRecords) rethrow;
      final stored = await account.keyMaterial();
      // Nothing to open, so the upload never landed: the failure worth
      // reporting is the one the upload itself gave, which is what tells an
      // offline device it could not reach the server.
      if (stored == null) rethrow;
      return _open(material: stored, secret: secret, ours: created.keyring);
    }
  }

  /// Turns the account's stored material and the secret offered into keys.
  ///
  /// [ours] is the keyring this device generated a moment ago, when there is
  /// one, and it is tried first: an upload answered ambiguously may well have
  /// landed, and if it did then the material that came back is the one our own
  /// recovery code opens. That is what keeps a dropped response from costing
  /// the account the only copy of a recovery code the server already holds
  /// material for.
  Future<Keyring> _open({
    required String material,
    required String? secret,
    Keyring? ours,
  }) async {
    final stored = KeyMaterial.decode(material);
    if (ours != null) {
      try {
        return await _keyringVault.unlock(
          material: stored,
          secret: ours.recoveryCode,
        );
      } on UnlockFailure {
        // It opens something else, so another device adopted this account
        // first and only its secret gets in from here.
      }
    }

    if (secret == null || secret.trim().isEmpty) {
      throw UnlockFailure(
        ours == null
            ? 'this account needs your recovery code or passphrase'
            : "another device set up this account's keys first, so this one "
                  "needs that device's recovery code",
      );
    }
    return _keyringVault.unlock(material: stored, secret: secret);
  }

  void dispose() => _session.dispose();
}
