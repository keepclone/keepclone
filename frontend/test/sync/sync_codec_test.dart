import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';

import '../support/test_keys.dart';

void main() {
  const recordId = '11111111-1111-4111-8111-111111111111';
  const otherRecordId = '22222222-2222-4222-8222-222222222222';

  group('PlaintextSyncCodec', () {
    const codec = PlaintextSyncCodec();

    test('a payload survives a round trip', () async {
      const payload = '{"document":{"type":"page"}}';

      final envelope = await codec.encode(payload, recordId: recordId);

      check(await codec.decode(envelope, recordId: recordId)).equals(payload);
    });

    test('the envelope declares its version and encoding', () async {
      final envelope =
          jsonDecode(await codec.encode('hello', recordId: recordId))
              as Map<String, Object?>;

      check(envelope['v']).equals(1);
      check(envelope['enc']).equals('none');
      check(envelope['data']).equals('hello');
    });

    test('an unknown encoding is rejected rather than guessed at', () async {
      final foreign = jsonEncode({'v': 1, 'enc': 'age-x25519', 'data': 'xxx'});

      await check(
        codec.decode(foreign, recordId: recordId),
      ).throws<SyncCodecException>();
    });

    test('a malformed envelope is rejected', () async {
      await check(
        codec.decode('not json', recordId: recordId),
      ).throws<SyncCodecException>();
      await check(
        codec.decode('[]', recordId: recordId),
      ).throws<SyncCodecException>();
      await check(
        codec.decode(jsonEncode({'v': 1, 'enc': 'none'}), recordId: recordId),
      ).throws<SyncCodecException>();
    });

    test(
      'payloads containing JSON are not confused with the envelope',
      () async {
        // The payload is itself a JSON document, so a decoder that unwrapped
        // one layer too many would silently return the wrong thing.
        const payload = '{"enc":"none","data":"inner"}';

        final envelope = await codec.encode(payload, recordId: recordId);

        check(await codec.decode(envelope, recordId: recordId)).equals(payload);
      },
    );
  });

  group('Aead1SyncCodec', () {
    late Aead1SyncCodec codec;

    setUp(() {
      codec = Aead1SyncCodec(suite: testSuite(), keyring: testKeyring());
    });

    test('a payload survives a round trip', () async {
      const payload = '{"document":{"type":"page"},"title":"Groceries"}';

      final envelope = await codec.encode(payload, recordId: recordId);

      check(await codec.decode(envelope, recordId: recordId)).equals(payload);
    });

    test('the payload is not in the envelope in the clear', () async {
      final envelope = await codec.encode(
        '{"title":"my private note"}',
        recordId: recordId,
      );

      check(envelope).not((it) => it.contains('my private note'));
      check(envelope).not((it) => it.contains('title'));
    });

    test('the envelope names the suite and the epoch it used', () async {
      final envelope =
          jsonDecode(await codec.encode('x', recordId: recordId))
              as Map<String, Object?>;

      check(envelope['v']).equals(1);
      check(envelope['enc']).equals('aead-1');
      final wraps = envelope['wrapped_keys']! as List;
      check(wraps.length).equals(1);
      final wrap = wraps.single as Map<String, Object?>;
      check(wrap['scheme']).equals('epoch');
      check(wrap['epoch']).equals(1);
    });

    test('every version gets a fresh content key', () async {
      // Two seals of the same payload must not produce the same bytes, or a
      // host could tell that a note was edited back to a previous value.
      final first = await codec.encode('same', recordId: recordId);
      final second = await codec.encode('same', recordId: recordId);

      check(second).not((it) => it.equals(first));
    });

    test('a ciphertext moved to another record will not open', () async {
      // The record id is bound in as additional authenticated data, so a
      // host cannot splice one note's content onto another
      // (`doc/encryption.md`).
      final envelope = await codec.encode('secret', recordId: recordId);

      await check(
        codec.decode(envelope, recordId: otherRecordId),
      ).throws<SyncCodecException>();
    });

    test('another account cannot open this account records', () async {
      final envelope = await codec.encode('secret', recordId: recordId);
      final stranger = Aead1SyncCodec(
        suite: testSuite(),
        keyring: testKeyring(epochKeyByte: 0x99),
      );

      await check(
        stranger.decode(envelope, recordId: recordId),
      ).throws<SyncCodecException>();
    });

    test(
      'a record from an epoch this device lacks is refused clearly',
      () async {
        final future = Aead1SyncCodec(
          suite: testSuite(),
          keyring: testKeyring(epochNumber: 7, epochKeyByte: 0x77),
        );
        final envelope = await future.encode('later', recordId: recordId);

        await check(
          codec.decode(envelope, recordId: recordId),
        ).throws<SyncCodecException>();
      },
    );

    test('records written before encryption existed still open', () async {
      // An account whose history predates keys must not become unreadable
      // the day its device upgrades.
      final legacy = await const PlaintextSyncCodec().encode(
        '{"title":"old note"}',
        recordId: recordId,
      );

      check(
        await codec.decode(legacy, recordId: recordId),
      ).equals('{"title":"old note"}');
    });

    test('a tampered ciphertext is refused, not returned wrong', () async {
      final envelope =
          jsonDecode(await codec.encode('secret', recordId: recordId))
              as Map<String, Object?>;
      final data = envelope['data']! as String;
      // Flip a bit of the ciphertext by XOR on the low bit of the first byte
      final bytes = base64Url.decode(base64Url.normalize(data));
      bytes[0] ^= 0x01;
      envelope['data'] = base64Url.encode(bytes).replaceAll('=', '');

      await check(
        codec.decode(jsonEncode(envelope), recordId: recordId),
      ).throws<SyncCodecException>();
    });

    test('an envelope with no wrapped key is refused', () async {
      final envelope = jsonEncode({
        'v': 1,
        'enc': 'aead-1',
        'wrapped_keys': <Object?>[],
        'nonce': 'AAAA',
        'data': 'AAAA',
      });

      await check(
        codec.decode(envelope, recordId: recordId),
      ).throws<SyncCodecException>();
    });

    test('an unknown suite is refused rather than guessed at', () async {
      final foreign = jsonEncode({'v': 1, 'enc': 'aead-2', 'data': 'xxx'});

      await check(
        codec.decode(foreign, recordId: recordId),
      ).throws<SyncCodecException>();
    });
  });
}
