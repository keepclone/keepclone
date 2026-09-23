import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/settings/theme_choice.dart';
import 'package:keepclone/settings/theme_mode_store.dart';

void main() {
  group('a read that finds no usable mode answers system', () {
    for (final (what, store) in [
      ('nothing stored', _Keystore()),
      ('an unknown value', _Keystore()..entries['shell.theme_mode'] = 'sepia'),
      ('a failed read', _Keystore(failing: true)),
      ('a read that throws', _Keystore(throwing: true)),
    ]) {
      test(what, () async {
        final mode = await ThemeModeStore(store).read();

        check(mode).equals(ThemeMode.system);
      });
    }

    test('a keystore that never answers', () async {
      final store = _Keystore(silent: true);

      final mode = await ThemeModeStore(
        store,
        timeout: const Duration(milliseconds: 10),
      ).read();

      check(mode).equals(ThemeMode.system);
    });
  });

  test('the first frame waits a second for the keystore, no more', () {
    check(
      ThemeModeStore(_Keystore()).timeout,
    ).equals(const Duration(seconds: 1));
  });

  testWidgets('a keystore that never answers gives system after a second', (
    tester,
  ) async {
    ThemeMode? mode;
    unawaited(
      ThemeModeStore(_Keystore(silent: true)).read().then((it) => mode = it),
    );

    await tester.pump(const Duration(milliseconds: 1100));

    check(mode).equals(ThemeMode.system);
  });

  test('a mode written is the mode read back', () async {
    final store = _Keystore();

    await ThemeModeStore(store).write(ThemeMode.dark);

    check(await ThemeModeStore(store).read()).equals(ThemeMode.dark);
  });

  test('a choice the keystore refused is still painted, and says so', () async {
    final choice = ThemeChoice(
      ThemeMode.system,
      ThemeModeStore(_Keystore(failing: true)),
    );

    final kept = await choice.choose(ThemeMode.dark);

    check(kept).isFalse();
    check(choice.value).equals(ThemeMode.dark);
  });
}

/// The keystore, as a map, with the ways a real one goes wrong.
final class _Keystore implements ShellSecureStore {
  _Keystore({this.failing = false, this.throwing = false, this.silent = false});

  final bool failing;
  final bool throwing;
  final bool silent;
  final entries = <String, String>{};

  static const _failure = ShellStoreError(
    unavailable: true,
    message: 'the keystore did not answer',
  );

  @override
  Future<StoreEntry> read(String name) async {
    if (silent) return Completer<StoreEntry>().future;
    if (throwing) throw StateError('no keystore');
    if (failing) return const StoreEntry.failed(failure: _failure);
    return StoreEntry.value(value: entries[name]);
  }

  @override
  Future<StoreWrite> write(String name, String value) async {
    if (failing) return const StoreWrite.failed(failure: _failure);
    entries[name] = value;
    return const StoreWrite.done();
  }

  @override
  Future<StoreWrite> remove(String name) async {
    entries.remove(name);
    return const StoreWrite.done();
  }
}
