import '../../core/core_bindings.dart';
import '../../shared/shared_words.dart';

/// What a screen says when the core did not answer at all: the actor is
/// not there, or it answered something the command cannot have
/// answered. Nothing of the thrown value is shown — it names a defect
/// in the seam rather than a state a person can act on, and a screen
/// that printed it would be rendering a `Command` and a `Reply`.
const nothingChanged = 'That did not work, and nothing was changed.';

/// The sentence a refusal gets, in one place.
///
/// **Nothing generated is ever rendered.** A screen switches on the
/// `Failure` and this is where the words live, so no `Command`,
/// `Reply`, `Failure` or `StoreEntry` can reach a `Text`, a `SnackBar`
/// or a log line by way of an interpolation. The two variants that
/// carry a message the platform wrote — the secret store's — show that
/// message and nothing else of themselves.
///
/// A screen with something better to say for one variant says it there
/// and falls back to this for the rest.
///
/// [nothingChanged] is the other half: what a screen says when the core
/// did not answer at all.
String refusalSentence(Failure failure) => switch (failure) {
  Failure_Offline() =>
    'Could not reach that server. Check the address, and that you are '
        'online.',
  Failure_ServerUnavailable() =>
    'That server is not answering at the moment. Nothing was changed.',
  Failure_UpgradeRequired() =>
    'This app is too old for this server. Update keepclone to connect '
        'this device.',
  Failure_SignedOut() => signedOut,
  Failure_AccountFull() =>
    'This account will take no more devices. Remove one from a device '
        'that is still signed in, then try again.',
  Failure_NotAKeepcloneServer() =>
    'Something answered at that address, but it is not a keepclone '
        'server.',
  Failure_RegistrationClosed() =>
    'This server does not create accounts. Ask whoever runs it for a '
        'key.',
  Failure_InvalidApiKey() =>
    'That key was not recognised. Check it, or make a new one from a '
        'device that is already signed in.',
  Failure_SecretRequired() =>
    'This account has keys already. Type its passphrase, or the '
        'recovery code from its recovery kit.',
  Failure_WrongSecret() =>
    'That passphrase or recovery code did not open this account.',
  Failure_KeysSetByAnotherDevice() =>
    'Another device set this account up while this one was joining. Try '
        'again.',
  Failure_AccountHasRecords() =>
    "This account's keys are missing from the server, so this device "
        'cannot join it yet. Put them back from a device that is still '
        'signed in, then try again.',
  Failure_KeyringNotHeld() =>
    "This device does not hold this account's keys, so it cannot put "
        'them back. Use a device that is still signed in.',
  Failure_NoKeyMaterial() =>
    "Your server has lost this account's keys, so there is nothing to "
        'open yet. Put them back from the account screen — this device '
        'still has them.',
  Failure_KeysUnusable() =>
    "This account's keys could not be read. Nothing was changed.",
  Failure_NoSuchDevice() => 'That device was already removed.',
  Failure_ThisDeviceCannotBeRevoked() =>
    'This device signs itself out from the account screen.',
  Failure_NoSuchApiKey() => 'That key was already revoked.',
  Failure_SecureStoreUnavailable(:final message) =>
    "This device's keystore did not answer, so nothing was written. "
        'Unlock the device and try again. $message',
  Failure_SecureStoreRefused(:final message) =>
    "This device's keystore would not keep the account's keys, so "
        'nothing was written. $message',
  Failure_PlainHttpNotConfirmed() =>
    'To connect over http://, tick the box above first.',
  _ => 'That did not work, and nothing was changed.',
};
