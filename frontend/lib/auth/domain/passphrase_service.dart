import '../../core/network/api_client.dart';
import '../data/auth_api_client.dart';
import 'key_material.dart';
import 'keyring.dart';
import 'keyring_vault.dart';

/// Setting, changing and removing the account's passphrase.
///
/// A passphrase is a second sealed copy of the same keyring, never a new key:
/// no record is re-encrypted and nothing on this device changes, so it costs
/// one small write whatever the account holds
/// (`doc/adr/0020-key-management.md`).
///
/// **The order is the whole of the safety.** The material is read, opened
/// with the secret the caller offered, rewrapped from what came out, and only
/// then written. Sealing the keyring the server's own material opened to is
/// what makes the new wrap agree with the recovery wrap beside it, so no
/// wrong answer can leave the account with a wrap nobody can open. There is
/// nothing to roll back either: the keyring on this device never changes, and
/// key material lives only on the server, so a failed upload leaves the
/// account exactly as it was.
class PassphraseService {
  const PassphraseService({
    required KeyringVault vault,
    required Keyring? Function() keyring,
    required AccountApiClient? Function() accountApi,
  }) : _vault = vault,
       _keyring = keyring,
       _accountApi = accountApi;

  final KeyringVault _vault;

  /// This device's unlocked keys, read per call rather than held: they arrive
  /// at sign-in and go when the user signs out.
  final Keyring? Function() _keyring;

  /// The current session's account API, read per call for the same reason one
  /// is read per call in `DevicesScreen` — a captured client would go on
  /// speaking for a session that has ended (`auth/auth_module.dart`).
  final AccountApiClient? Function() _accountApi;

  /// Whether the account can be unlocked with a passphrase today.
  ///
  /// A round trip, because only the server knows: the wrap the user is asking
  /// about is not the one this device unlocked with.
  ///
  /// Throws [ApiException] when the server cannot be reached or holds no key
  /// material.
  Future<bool> hasPassphrase() async {
    final material = await _storedMaterial();
    return material.hasPassphrase;
  }

  /// Sets [passphrase], replacing the current one if the account has one.
  ///
  /// [current] is the passphrase or the recovery code the account already
  /// opens with, and is required exactly when there is a passphrase to
  /// replace — an account with none has no secret to prove, and this device
  /// is unlocked already. Either secret is accepted where one is needed,
  /// because forgetting the passphrase and reaching for the recovery code is
  /// the case `doc/recovery.md` sends here.
  ///
  /// Throws [UnlockFailure] when [current] does not open the account, and
  /// [ApiException] when the server cannot be reached. Neither writes
  /// anything.
  Future<void> setPassphrase({
    required String passphrase,
    String? current,
  }) async {
    final material = await _storedMaterial();
    final keyring = await _keyringBehind(material, current);
    final rewrapped = await _vault.withPassphrase(
      keyring: keyring,
      material: material,
      passphrase: passphrase,
    );
    await _upload(rewrapped);
  }

  /// Removes the passphrase, leaving the recovery code as the only way in.
  ///
  /// [current] is the passphrase or the recovery code, and is verified for
  /// the same reason a sign-out is confirmed: this takes away a way in, and
  /// whoever has the device in front of them is not necessarily whose account
  /// it is.
  ///
  /// Throws [UnlockFailure] when [current] does not open the account, and
  /// [ApiException] when the server cannot be reached.
  Future<void> removePassphrase({required String current}) async {
    final material = await _storedMaterial();
    // Before the write and not after: dropping the wrap is what makes the
    // passphrase stop working, and a wrong guess must not achieve it.
    await _keyringBehind(material, current);
    await _upload(_vault.withoutPassphrase(material));
  }

  /// The keyring the account's stored material opens to, which is both the
  /// check that [secret] is right and the thing a new wrap has to seal.
  ///
  /// With no passphrase set there is nothing for the user to prove, so the
  /// device's own recovery code stands in. That is not a formality: it is
  /// what catches material belonging to a *different* keyring, which a first
  /// passphrase would otherwise be sealed against while the recovery wrap
  /// beside it opened something else.
  Future<Keyring> _keyringBehind(KeyMaterial material, String? secret) {
    if (material.hasPassphrase) {
      if (secret == null || secret.isEmpty) {
        throw const UnlockFailure(
          'this account already has a passphrase, so changing it needs the '
          'current one or the recovery code',
        );
      }
      return _vault.unlock(material: material, secret: secret);
    }
    return _vault.unlock(
      material: material,
      secret: _requireKeyring().recoveryCode,
    );
  }

  Future<KeyMaterial> _storedMaterial() async {
    final stored = await _requireAccount().keyMaterial();
    if (stored == null) {
      // `AccountApiClient` reports the 404 as null so the caller can decide
      // what it means. Here it means the account has no keys to rewrap, which
      // a signed-in device holding a keyring should never see.
      throw const ApiException(
        message: 'this account has no key material',
        error: 'no_key_material',
      );
    }
    return KeyMaterial.decode(stored);
  }

  Future<void> _upload(KeyMaterial material) =>
      _requireAccount().replaceKeyMaterial(material.encode());

  /// Throws rather than returning null: reaching here signed out is a wiring
  /// mistake, since the sign-in gate replaces every screen that could ask.
  AccountApiClient _requireAccount() {
    final account = _accountApi();
    if (account == null) {
      throw StateError('changing the passphrase needs a signed-in session');
    }
    return account;
  }

  Keyring _requireKeyring() {
    final keyring = _keyring();
    if (keyring == null) {
      throw StateError('changing the passphrase needs the account keys');
    }
    return keyring;
  }
}
