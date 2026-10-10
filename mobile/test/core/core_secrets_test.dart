import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

/// The hand-written half of the secrets claim: **no string this shell
/// renders from a `Command` or a `Reply` carrying a secret holds the
/// plaintext.**
///
/// The other half — that the generated value renders nothing either —
/// needs a real handle and lives in
/// `mobile/packages/keepclone_core/test/secrets_test.dart`, which runs
/// against the core library.
///
/// It holds here because a `SecretString` is a handle: `freezed` prints
/// every field of a variant, and what it prints for this one is an
/// object with no `toString()` of its own. The day a widened
/// `rust_input` makes the secret a plain Dart `String`, the stub below
/// stops type-checking and this file fails rather than the leak going
/// unnoticed.
void main() {
  const plaintext = 'correct horse battery staple';
  final secret = _AHandle(plaintext);

  test('a command carrying a secret renders no plaintext', () {
    final commands = <Command>[
      Command.enrol(
        baseUrl: 'https://notes.test',
        apiKey: secret,
        secret: secret,
        plainHttpConfirmed: false,
      ),
      Command.restoreKeysAndEnrol(
        baseUrl: 'https://notes.test',
        apiKey: secret,
        plainHttpConfirmed: false,
      ),
      Command.setPassphrase(current: secret, passphrase: secret),
      Command.removePassphrase(current: secret),
    ];

    for (final command in commands) {
      check(
        because: '$command',
        _everyRendering(command),
      ).not((it) => it.contains(plaintext));
    }
  });

  test('a reply carrying a secret renders no plaintext', () {
    final replies = <Reply>[
      Reply.accountCreated(accountId: 'a1', apiKey: secret),
      Reply.recoveryKit(
        serverUrl: 'https://notes.test',
        apiKey: secret,
        recoveryCode: secret,
      ),
      Reply.apiKeyMinted(keyId: 'k1', apiKey: secret),
    ];

    for (final reply in replies) {
      check(
        because: '$reply',
        _everyRendering(reply),
      ).not((it) => it.contains(plaintext));
    }
  });

  test('a refusal the shell throws renders no plaintext', () {
    const refused = CoreRefused(
      Failure.secureStoreUnavailable(message: 'the keystore did not answer'),
    );

    check(refused.toString()).not((it) => it.contains(plaintext));
  });
}

/// Every string this shell can make out of the value without reaching
/// for the one named crossing.
String _everyRendering(Object value) =>
    '${value.toString()} ${value.hashCode} ${value.runtimeType}';

/// A secret as it crosses: a handle with nothing to print.
///
/// It holds the plaintext so that a rendering which reached it would
/// show it — which is what makes the assertion above able to fail.
final class _AHandle implements SecretString {
  _AHandle(this.plaintext);

  final String plaintext;

  @override
  void dispose() {}

  @override
  bool get isDisposed => false;
}
