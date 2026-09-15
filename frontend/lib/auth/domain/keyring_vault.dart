import '../../core/crypto/crypto_suite.dart';
import 'key_material.dart';
import 'keyring.dart';

/// Thrown when nothing offered opens the account's keys.
class UnlockFailure implements Exception {
  const UnlockFailure(this.message);

  final String message;

  @override
  String toString() => 'UnlockFailure: $message';
}

/// Creating, opening and rewrapping an account's keyring.
///
/// The one place that turns a human secret into the account's keys, so every
/// rule about which secret stretches and which does not lives here rather than
/// being restated at each call site.
class KeyringVault {
  const KeyringVault(this._suite);

  final CryptoSuite _suite;

  /// The purpose string that separates this derivation from any other use of
  /// the same recovery code.
  static const String _recoveryInfo = 'keepclone-keyring';

  /// Builds a new account's keys and the material the server will hold.
  ///
  /// Nothing is prompted for: the recovery code is generated, so account
  /// creation stays one unattended step and the first run is still "open the
  /// app and write a note" (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
  Future<({Keyring keyring, KeyMaterial material})> create() async {
    final keyring = await Keyring.generate(_suite);
    return (keyring: keyring, material: await materialFor(keyring));
  }

  /// The key material an account holding [keyring] should have: the recovery
  /// wrap, and nothing else.
  ///
  /// Rebuildable with no secret from the user, because the recovery code
  /// lives *inside* the keyring — which is what lets a device that still
  /// holds one put back key material the server lost (`doc/recovery.md`).
  ///
  /// A passphrase wrap cannot be rebuilt this way and is deliberately not
  /// invented: it is sealed under a secret only the user has, so an account
  /// rebuilt from here comes back with the recovery wrap alone.
  Future<KeyMaterial> materialFor(Keyring keyring) async =>
      KeyMaterial([await _wrapUnderRecoveryCode(keyring)]);

  /// Opens the keyring with whichever secret the user has.
  ///
  /// Tries the passphrase wrap and the recovery wrap in turn rather than
  /// asking the user which they typed, because they know what they wrote down
  /// and should not have to classify it.
  ///
  /// Throws [UnlockFailure] when neither opens.
  Future<Keyring> unlock({
    required KeyMaterial material,
    required String secret,
  }) async {
    final passphraseWrap = material.wrapFor(WrapMethod.passphrase);
    if (passphraseWrap != null) {
      final opened = await _tryOpen(
        passphraseWrap,
        await _passphraseKey(passphraseWrap, secret),
      );
      if (opened != null) return opened;
    }

    final recoveryWrap = material.wrapFor(WrapMethod.recovery);
    if (recoveryWrap != null) {
      final opened = await _tryOpen(recoveryWrap, _recoveryKey(secret));
      if (opened != null) return opened;
    }

    throw const UnlockFailure(
      'that passphrase or recovery code does not open this account',
    );
  }

  /// Adds or replaces the passphrase wrap.
  ///
  /// **Not a rotation.** The keyring is unchanged and no record is
  /// re-encrypted; only a second sealed copy of the same keys appears, so this
  /// costs one small write whatever the account holds.
  Future<KeyMaterial> withPassphrase({
    required Keyring keyring,
    required KeyMaterial material,
    required String passphrase,
  }) async {
    const cost = PassphraseCost();
    final salt = _suite.randomBytes(16);
    final key = await _suite.stretchPassphrase(
      passphrase: passphrase,
      salt: salt,
      cost: cost,
    );

    return KeyMaterial([
      // The recovery wrap survives a passphrase being set: losing the
      // passphrase must not cost the account its written-down way back in.
      ...material.wraps.where((wrap) => wrap.method != WrapMethod.passphrase),
      KeyringWrap(
        method: WrapMethod.passphrase,
        cost: cost,
        salt: salt,
        sealed: await _suite.seal(key: key, plaintext: keyring.encode()),
      ),
    ]);
  }

  /// Removes the passphrase, leaving the recovery code as the only way in.
  KeyMaterial withoutPassphrase(KeyMaterial material) => KeyMaterial([
    ...material.wraps.where((wrap) => wrap.method != WrapMethod.passphrase),
  ]);

  Future<KeyringWrap> _wrapUnderRecoveryCode(Keyring keyring) async =>
      KeyringWrap(
        method: WrapMethod.recovery,
        sealed: await _suite.seal(
          key: _recoveryKey(keyring.recoveryCode),
          plaintext: keyring.encode(),
        ),
      );

  /// Normalised first, so how the code was transcribed cannot matter.
  List<int> _recoveryKey(String code) => _suite.deriveFromHighEntropy(
    secret: RecoveryCode.normalize(code),
    info: _recoveryInfo,
  );

  /// The slow one, and the reason an unlock takes as long as it does.
  ///
  /// How long it takes on each platform is a decision input rather than a
  /// detail, and it is recorded where the decision is
  /// (`doc/adr/0037-web-is-a-supported-target/unlock-measurement.md`), which
  /// also says how to take it again. Nothing here times it: an instrument in
  /// this method reaches nothing at all in a release web build, and on a
  /// device it would put a wrong-passphrase attempt in the log beside every
  /// real unlock.
  Future<List<int>> _passphraseKey(KeyringWrap wrap, String passphrase) =>
      _suite.stretchPassphrase(
        passphrase: passphrase,
        salt: wrap.salt ?? const [],
        cost: wrap.cost ?? const PassphraseCost(),
      );

  /// Returns null rather than throwing, so the caller can try the next wrap.
  Future<Keyring?> _tryOpen(KeyringWrap wrap, List<int> key) async {
    try {
      return Keyring.decode(await _suite.open(key: key, sealed: wrap.sealed));
    } on DecryptionFailure {
      return null;
    }
  }
}
