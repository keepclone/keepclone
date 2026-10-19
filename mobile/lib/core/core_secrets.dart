/// The only two crossings a secret has, and the only file that names
/// them.
///
/// A passphrase, a recovery code, an API key and a picture upload's
/// token travel through the vocabulary as a `SecretString`, which
/// arrives in Dart as a handle with no fields: nothing a generated
/// `toString()` can print,
/// and nothing a log line can pick up. [plaintextOf] is the one way
/// back, and it is the line a reviewer greps for.
library;

import 'core_bindings.dart';

/// What the user typed, on its way into a command.
Future<SecretString> secretOf(String text) => secretFromText(text: text);

/// The plaintext, for the two places that have to use it.
///
/// One is the recovery kit and the API key a person copies out; nothing
/// there holds what it answers longer than the widget showing it. The
/// other is a picture upload's `Authorization` value, revealed by
/// `lib/sync/picture_uploads.dart` at the call that hands the order to
/// the platform, which keeps it in memory for that request and writes
/// it nowhere. Nothing else calls this.
Future<String> plaintextOf(SecretString secret) => revealSecret(secret: secret);
