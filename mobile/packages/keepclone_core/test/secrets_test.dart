import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone_core/keepclone_core.dart';

/// The generated half of the secrets claim, against the real library:
/// **a `Command` or a `Reply` carrying a secret prints no plaintext**,
/// and the one way back to it is a named call.
///
/// `freezed` prints every field of a variant and 2.13 has no attribute
/// that excludes one, so the property does not come from the printing —
/// it comes from `SecretString` living outside the scanned prefix and
/// crossing as a handle. That is a silent default
/// (`core/doc/architecture/bindings.md`), and this is what would fail if
/// it ever stopped holding.
void main() {
  setUpAll(() async {
    final path = Platform.environment['KEEPCLONE_CORE_LIB'] ?? _hostLibrary;
    if (!File(path).existsSync()) {
      fail(
        'no core library at $path; run '
        '`cd core && cargo build -p keepclone-flutter` first',
      );
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(path));
  });

  const plaintext = 'correct horse battery staple';

  test('a command carrying a secret prints no plaintext', () async {
    final secret = await secretFromText(text: plaintext);

    final command = Command.enrol(
      baseUrl: 'https://notes.test',
      apiKey: secret,
      secret: secret,
      plainHttpConfirmed: false,
    );

    check(command.toString()).not((it) => it.contains(plaintext));
  });

  test('a reply carrying a secret prints no plaintext', () async {
    final secret = await secretFromText(text: plaintext);

    final reply = Reply.recoveryKit(
      serverUrl: 'https://notes.test',
      apiKey: secret,
      recoveryCode: secret,
    );

    check(reply.toString()).not((it) => it.contains(plaintext));
  });

  test('the one named crossing is what gives the plaintext back', () async {
    final secret = await secretFromText(text: plaintext);

    check(await revealSecret(secret: secret)).equals(plaintext);
  });
}

const _hostLibrary = '../../../core/target/debug/libkeepclone_flutter.so';
