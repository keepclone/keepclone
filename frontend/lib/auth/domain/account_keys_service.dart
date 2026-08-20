import '../../core/network/api_client.dart';
import '../data/auth_api_client.dart';
import 'keyring.dart';
import 'keyring_vault.dart';

/// What putting the account's keys back achieved.
///
/// Both values mean the account holds keys again, which is why the caller
/// gets an outcome rather than an exception for the second one: a repair that
/// arrives after another device's is not a failure, and the surfaces that
/// showed the state have the same thing to do either way.
enum KeyRestoration {
  /// This device's keyring is the account's key material again.
  restored,

  /// Another device put the keys back first, so nothing was uploaded.
  alreadyRestored,
}

/// Whether the server still holds this account's keys, and putting them back
/// when it does not.
///
/// An account can lose its key material while every record stays sealed and
/// readable — an operator restores a backup that did not carry the row
/// (`doc/security.md`). A device enrolled before that still holds the keyring
/// in its keychain, reads every note and goes on syncing; what it lacked was
/// any way to hand the keyring back.
///
/// **It can be rebuilt with no secret from the user**, because the recovery
/// code lives inside the keyring. What goes up is the recovery wrap alone: a
/// passphrase wrap is sealed under something only the user knows, so a
/// repaired account comes back without one and the passphrase has to be set
/// again.
///
/// **Only the keyring behind the live session is ever uploaded.** There is no
/// path that passes one in, which is what stops a device enrolled into a
/// *different* account from sealing this one's future records under keys that
/// open none of its past ones.
class AccountKeysService {
  const AccountKeysService({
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

  /// The current session's account API, read per call for the same reason
  /// `PassphraseService` reads one per call — a captured client would go on
  /// speaking for a session that has ended (`auth/auth_module.dart`).
  final AccountApiClient? Function() _accountApi;

  /// Whether the account's keys are gone from the server **and** this device
  /// could put them back.
  ///
  /// False for a device holding no keyring, deliberately: it has nothing to
  /// offer, and telling it about a repair it cannot perform would only point
  /// it at the destructive way out.
  ///
  /// Throws [ApiException] when the server cannot be reached, which is not
  /// this answer — an offline device knows nothing about the account's keys.
  Future<bool> keysMissing() async {
    if (_keyring() == null) return false;
    return await _requireAccount().keyMaterial() == null;
  }

  /// Puts the account's keys back from the keyring this device holds.
  ///
  /// A create and never a replace: material that already exists is left byte
  /// for byte as it is, and this reports [KeyRestoration.alreadyRestored]
  /// rather than overwriting it — which is the mistake the whole of the
  /// create semantics exists to prevent (`doc/encryption.md`).
  ///
  /// Throws [StateError] when this device holds no keyring, which is a wiring
  /// mistake: nothing offers the repair to a device that has nothing to give.
  /// Throws [ApiException] when the server cannot be reached, or refuses for
  /// any other reason; nothing is changed either way.
  Future<KeyRestoration> restoreFromThisDevice() async {
    final material = await _vault.materialFor(_requireKeyring());
    try {
      await _requireAccount().restoreKeyMaterial(material.encode());
      return KeyRestoration.restored;
    } on ApiException catch (exception) {
      if (exception.error != 'key_material_exists') rethrow;
      return KeyRestoration.alreadyRestored;
    }
  }

  /// Throws rather than returning null: reaching here signed out is a wiring
  /// mistake, since the sign-in gate replaces every screen that could ask.
  AccountApiClient _requireAccount() {
    final account = _accountApi();
    if (account == null) {
      throw StateError("reading the account's keys needs a signed-in session");
    }
    return account;
  }

  Keyring _requireKeyring() {
    final keyring = _keyring();
    if (keyring == null) {
      throw StateError('putting the keys back needs the keys');
    }
    return keyring;
  }
}
