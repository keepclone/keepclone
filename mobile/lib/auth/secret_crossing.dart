import '../core/core_bindings.dart';
import '../core/core_secrets.dart' as secrets;

/// The slice's one way to a secret, and the **only file under
/// `lib/auth/` that names either crossing**.
///
/// A class rather than two calls, for one reason: the way in reaches a
/// generated function in the core's library, and `fvm flutter test`
/// runs with no library present — so a screen calling it directly could
/// not be driven by a widget test at all. The default is the real pair;
/// a test hands its own.
class SecretCrossing {
  const SecretCrossing();

  /// What the person typed, on its way into a command. Called where the
  /// command is built and never while they are typing.
  Future<SecretString> of(String text) => secrets.secretOf(text);

  /// The plaintext, for the one widget that has to show it — the
  /// recovery kit — and only while that widget is on screen.
  Future<String> revealed(SecretString secret) => secrets.plaintextOf(secret);
}
