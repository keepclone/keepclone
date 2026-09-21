/// The only two crossings a secret has, and the only file that names
/// them.
///
/// A passphrase, a recovery code and an API key travel through the
/// command vocabulary as a `SecretString`, which arrives in Dart as a
/// handle with no fields: nothing a generated `toString()` can print,
/// and nothing a log line can pick up. [plaintextOf] is the one way
/// back, and it is the line a reviewer greps for.
library;

import 'core_bindings.dart';

/// What the user typed, on its way into a command.
Future<SecretString> secretOf(String text) => secretFromText(text: text);

/// The plaintext, for the one place that has to show it: the recovery
/// kit and the API key a person copies out. Nothing else calls this, and
/// nothing holds what it answers longer than the widget showing it.
Future<String> plaintextOf(SecretString secret) => revealSecret(secret: secret);
