import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';

void main() {
  const codec = PlaintextSyncCodec();

  test('a payload survives a round trip', () {
    const payload = '{"document":{"type":"page"}}';

    check(codec.decode(codec.encode(payload))).equals(payload);
  });

  test('the envelope declares its version and encoding', () {
    final envelope =
        jsonDecode(codec.encode('hello')) as Map<String, Object?>;

    check(envelope['v']).equals(1);
    check(envelope['enc']).equals('none');
    check(envelope['data']).equals('hello');
  });

  test('an unknown encoding is rejected rather than guessed at', () {
    // What a device with encryption enabled would send to one without it.
    final foreign = jsonEncode({'v': 1, 'enc': 'age-x25519', 'data': 'xxx'});

    check(() => codec.decode(foreign)).throws<SyncCodecException>();
  });

  test('a malformed envelope is rejected', () {
    check(() => codec.decode('not json')).throws<SyncCodecException>();
    check(() => codec.decode('[]')).throws<SyncCodecException>();
    check(
      () => codec.decode(jsonEncode({'v': 1, 'enc': 'none'})),
    ).throws<SyncCodecException>();
  });

  test('payloads containing JSON are not confused with the envelope', () {
    // The payload is itself a JSON document, so a decoder that unwrapped one
    // layer too many would silently return the wrong thing.
    const payload = '{"enc":"none","data":"inner"}';

    check(codec.decode(codec.encode(payload))).equals(payload);
  });
}
