import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode;

import '../core/core_bindings.dart';
import '../core/secure_store_adapter.dart';

/// This device's theme mode, kept in the keystore the core's port
/// already uses, under a name of the shell's own.
///
/// **The name is one the core never names**, and that is what keeps
/// the mode across a sign-out: the core removes `keyring` and
/// `device_token` and nothing else, so an entry under any other name
/// is bound to the device rather than to the account. It is one of the
/// two preferences the shell keeps, with the log's level: bound to no
/// account, and saying nothing about anybody's notes
/// (`mobile/doc/architecture/settings.md`).
///
/// **A read never fails and never waits long.** It runs before
/// `runApp`, so a keystore that does not answer within [timeout] — or
/// answers with a failure, nothing, or a value this build does not
/// know — answers [ThemeMode.system], and the app starts. Nothing read
/// is logged: an entry prints its value.
final class ThemeModeStore {
  const ThemeModeStore(
    this._store, {
    this.timeout = const Duration(seconds: 1),
  });

  final ShellSecureStore _store;

  /// How long the first frame waits for the keystore.
  final Duration timeout;

  static const _name = 'shell.theme_mode';

  /// The stored mode, or [ThemeMode.system] for anything else.
  Future<ThemeMode> read() async {
    try {
      final entry = await _store.read(_name).timeout(timeout);
      return switch (entry) {
        StoreEntry_Value(:final value) => _modeNamed(value),
        _ => ThemeMode.system,
      };
    } on Object {
      return ThemeMode.system;
    }
  }

  /// Keeps [mode], and says whether the keystore took it.
  Future<bool> write(ThemeMode mode) async {
    try {
      final written = await _store.write(_name, mode.name);
      return written is StoreWrite_Done;
    } on Object {
      return false;
    }
  }

  static ThemeMode _modeNamed(String? name) => ThemeMode.values.firstWhere(
    (mode) => mode.name == name,
    orElse: () => ThemeMode.system,
  );
}
