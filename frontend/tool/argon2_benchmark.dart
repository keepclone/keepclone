// Measures Argon2id in pure Dart, which is the one thing that decides whether
// `package:cryptography` can carry this project's key derivation or whether we
// take a native libsodium binding instead (doc/adr/0020-key-management.md).
//
// Run with: fvm dart run tool/argon2_benchmark.dart
//
// A desktop number is a lower bound, not an answer: a mid-range phone is
// several times slower, so treat anything above ~500 ms here as unusable in
// the app.

// Printing is this script's entire output; it is a command-line tool, not
// app code that should be routing through a logger.
// ignore_for_file: avoid_print

import 'dart:convert';

import 'package:cryptography/cryptography.dart';

Future<void> main() async {
  final secret = SecretKey(utf8.encode('correct horse battery staple'));
  final nonce = utf8.encode('sixteen-byte-slt');

  for (final params in _candidates) {
    final algorithm = Argon2id(
      memory: params.memoryKiB,
      parallelism: params.parallelism,
      iterations: params.iterations,
      hashLength: 32,
    );

    // One untimed run first: the first call pays for any lazy setup, and that
    // cost is not what a user waits for on their second unlock.
    await algorithm.deriveKey(secretKey: secret, nonce: nonce);

    final stopwatch = Stopwatch()..start();
    await algorithm.deriveKey(secretKey: secret, nonce: nonce);
    stopwatch.stop();

    print('${params.label.padRight(34)} ${stopwatch.elapsedMilliseconds} ms');
  }
}

class _Params {
  const _Params(this.label, this.memoryKiB, this.iterations, this.parallelism);

  final String label;
  final int memoryKiB;
  final int iterations;
  final int parallelism;
}

// Only p=1 is a candidate: p>1 makes package:cryptography spawn isolates per
// lane, which hangs under flutter_test and has no counterpart on web.
const _candidates = [
  _Params('OWASP minimum  m=19MiB t=2 p=1', 19456, 2, 1),
  _Params('candidate      m=32MiB t=2 p=1', 32768, 2, 1),
  _Params('candidate      m=64MiB t=2 p=1', 65536, 2, 1),
  _Params('candidate      m=64MiB t=3 p=1', 65536, 3, 1),
];
