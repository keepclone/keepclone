import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('an entry that was never written reads as absent', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => null);

    final answered = await const SecureStoreAdapter().read('keyring');

    check(answered).equals(const StoreEntry.value(value: null));
  });

  test('a keystore that throws is answered, never rethrown', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'Locked'),
    );

    final answered = await const SecureStoreAdapter().read('keyring');

    check(answered).isA<StoreEntry_Failed>()
      ..has((it) => it.failure.unavailable, 'unavailable').isFalse()
      ..has((it) => it.failure.message, 'message').contains('Locked');
  });

  test('a keystore that never answers becomes unavailable', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) => Completer<String?>().future,
    );

    final answered = await const SecureStoreAdapter(
      timeout: Duration(milliseconds: 20),
    ).write('keyring', 'a keyring document');

    check(answered)
        .isA<StoreWrite_Failed>()
        .has((it) => it.failure.unavailable, 'unavailable')
        .isTrue();
  });

  test('a refusal never carries the value it was asked to store', () async {
    const value = 'a keyring document nobody else may see';
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'Locked', message: value),
    );

    final answered = await const SecureStoreAdapter().write('keyring', value);

    check(answered)
        .isA<StoreWrite_Failed>()
        .has((it) => it.failure.message, 'message')
        .not((it) => it.contains(value));
  });
}
