import 'core_bindings.dart';
import 'core_client.dart';

/// The device's own lifecycle: the phase a shell routes on, the way onto
/// an account and off it, the passphrase, the recovery kit and the API
/// keys.
///
/// Every method answers the value and throws [CoreRefused] for a
/// refusal, so a screen that branches on a particular one writes
/// `on CoreRefused catch (e) { switch (e.failure) {...} }`.
extension CoreAccount on CoreClient {
  /// The shell is (re)starting: the phase is settled from what the
  /// device holds, every open view is dropped, and the status and every
  /// unacknowledged notice are announced on the stream.
  Future<void> startSession() => reading(
    const Command.start(),
    (reply) => reply is Reply_Started ? true : null,
  );

  Future<Phase> phase() => reading(
    const Command.phase(),
    (reply) => switch (reply) {
      Reply_Phase(:final phase) => phase,
      _ => null,
    },
  );

  /// How the core reads an address the person typed, asked of the text
  /// before anything is sent to it. The verdict is the core's: the
  /// screen draws it and judges nothing itself (ADR-0044). It answers in
  /// every phase and sends no request.
  ///
  /// A server name typed with no scheme comes back as
  /// `completedAddress`, the `https://` address the verdict is on; the
  /// screen shows it and sends it in place of the text. `null` for any
  /// other text, whose verdict is on the text itself.
  Future<({AddressVerdict verdict, String? completedAddress})> addressVerdict(
    String typed,
  ) => reading(
    Command.addressVerdict(typed: typed),
    (reply) => switch (reply) {
      Reply_AddressVerdict(:final verdict, :final completedAddress) => (
        verdict: verdict,
        completedAddress: completedAddress,
      ),
      _ => null,
    },
  );

  Future<ServerDescription> serverInfo(String baseUrl) => reading(
    Command.serverInfo(baseUrl: baseUrl),
    (reply) => switch (reply) {
      Reply_ServerDescribed(:final server) => server,
      _ => null,
    },
  );

  /// A new account on that server, and the API key that joins a device
  /// to it. The key is a handle; `plaintextOf` is what shows it.
  ///
  /// `plainHttpConfirmed` is the person's agreement to send a key over a
  /// link that is not encrypted (ADR-0044). Without it the core refuses
  /// an address that is not `https://` with
  /// `Failure.plainHttpNotConfirmed`, and sends nothing. The same holds
  /// for [enrol] and [restoreKeysAndEnrol].
  Future<Reply_AccountCreated> createAccount(
    String baseUrl, {
    required bool plainHttpConfirmed,
  }) => reading(
    Command.createAccount(
      baseUrl: baseUrl,
      plainHttpConfirmed: plainHttpConfirmed,
    ),
    (reply) => switch (reply) {
      Reply_AccountCreated created => created,
      _ => null,
    },
  );

  /// Joins this device to the account. `secret` is the passphrase or
  /// the recovery code — the keyring opens on either, and the screen
  /// has one field — and is absent for a new account.
  Future<Reply_Enrolled> enrol({
    required String baseUrl,
    required SecretString apiKey,
    SecretString? secret,
    required bool plainHttpConfirmed,
  }) => reading(
    Command.enrol(
      baseUrl: baseUrl,
      apiKey: apiKey,
      secret: secret,
      plainHttpConfirmed: plainHttpConfirmed,
    ),
    (reply) => switch (reply) {
      Reply_Enrolled enrolled => enrolled,
      _ => null,
    },
  );

  /// Joins an account whose server lost its key material, from a device
  /// still holding the keyring.
  Future<Reply_Enrolled> restoreKeysAndEnrol({
    required String baseUrl,
    required SecretString apiKey,
    required bool plainHttpConfirmed,
  }) => reading(
    Command.restoreKeysAndEnrol(
      baseUrl: baseUrl,
      apiKey: apiKey,
      plainHttpConfirmed: plainHttpConfirmed,
    ),
    (reply) => switch (reply) {
      Reply_Enrolled enrolled => enrolled,
      _ => null,
    },
  );

  /// Opens the account and bootstraps it, which is one act: a freshly
  /// enrolled device has to, and being offline is one of the outcomes
  /// rather than a failure.
  Future<PassOutcome> openAccount(String appVersion) => reading(
    Command.open(appVersion: appVersion),
    (reply) => switch (reply) {
      Reply_Opened(:final bootstrap) => bootstrap,
      _ => null,
    },
  );

  /// Takes this device off the account. Run twice it is still a sign
  /// out: removing an entry that is not there is not an error.
  Future<void> signOut() => doing(const Command.signOut());

  /// Whether a passphrase is set on the account.
  Future<bool> passphraseIsSet() => reading(
    const Command.passphrase(),
    (reply) => switch (reply) {
      Reply_Passphrase(:final set_) => set_,
      _ => null,
    },
  );

  Future<void> setPassphrase({
    SecretString? current,
    required SecretString passphrase,
  }) => doing(Command.setPassphrase(current: current, passphrase: passphrase));

  Future<void> removePassphrase({SecretString? current}) =>
      doing(Command.removePassphrase(current: current));

  /// Puts key material the server lost back, from this device's
  /// keyring. `alreadyRestored` is the answer when another device got
  /// there first.
  Future<bool> restoreKeys() => reading(
    const Command.restoreKeys(),
    (reply) => switch (reply) {
      Reply_KeysRestored(:final alreadyRestored) => alreadyRestored,
      _ => null,
    },
  );

  /// The server, the API key and the recovery code, as handles.
  Future<Reply_RecoveryKit> recoveryKit() => reading(
    const Command.recoveryKit(),
    (reply) => switch (reply) {
      Reply_RecoveryKit kit => kit,
      _ => null,
    },
  );

  Future<List<ApiKey>> apiKeys() => reading(
    const Command.apiKeys(),
    (reply) => switch (reply) {
      Reply_ApiKeys(:final keys) => keys,
      _ => null,
    },
  );

  Future<Reply_ApiKeyMinted> mintApiKey() => reading(
    const Command.mintApiKey(),
    (reply) => switch (reply) {
      Reply_ApiKeyMinted minted => minted,
      _ => null,
    },
  );

  Future<void> revokeApiKey(String keyId) =>
      doing(Command.revokeApiKey(keyId: keyId));
}
