import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../core/core_bindings.dart';
import '../core/secure_store_adapter.dart';

/// How much the log on this phone records, as the person picks it.
///
/// Five, not every level `package:logging` has: nothing here writes
/// lines that `FINER`, `FINEST` or `SHOUT` would tell apart from their
/// neighbours.
enum LogLevelOption {
  everything(Level.ALL),
  information(Level.INFO),
  warningsAndErrors(Level.WARNING),
  errorsOnly(Level.SEVERE),
  off(Level.OFF);

  const LogLevelOption(this.level);

  /// The lowest level a record needs to be kept.
  final Level level;

  /// What a phone records before the person has chosen: enough that
  /// the first report already says how sync went.
  static const standard = information;
}

/// This device's [LogLevelOption], kept in the keystore the core's port
/// already uses, under a name of the shell's own — as the theme mode is
/// (`mobile/doc/architecture/settings.md`).
///
/// **A read never fails and never waits long**: a keystore that does
/// not answer within [timeout], or answers anything this build does not
/// know, answers [LogLevelOption.standard].
final class LogLevelStore {
  const LogLevelStore(this._store, {this.timeout = const Duration(seconds: 1)});

  final ShellSecureStore _store;

  /// How long the start waits for the keystore.
  final Duration timeout;

  static const _name = 'shell.log_level';

  Future<LogLevelOption> read() async {
    try {
      final entry = await _store.read(_name).timeout(timeout);
      return switch (entry) {
        StoreEntry_Value(:final value) => _optionNamed(value),
        _ => LogLevelOption.standard,
      };
    } on Object {
      return LogLevelOption.standard;
    }
  }

  /// Keeps [option], and says whether the keystore took it.
  Future<bool> write(LogLevelOption option) async {
    try {
      final written = await _store.write(_name, option.name);
      return written is StoreWrite_Done;
    } on Object {
      return false;
    }
  }

  static LogLevelOption _optionNamed(String? name) =>
      LogLevelOption.values.firstWhere(
        (option) => option.name == name,
        orElse: () => LogLevelOption.standard,
      );
}

/// The level the log records now, and the one way to change it.
///
/// It exists before the keystore has answered, at
/// [LogLevelOption.standard], because the root logger's listener is
/// set up first in `main()`; [load] then moves it to what was kept, and
/// [known] says when the level is the person's and not the default.
final class LogLevelChoice extends ValueNotifier<LogLevelOption> {
  LogLevelChoice(this._store) : super(LogLevelOption.standard);

  final LogLevelStore _store;
  final _known = Completer<void>();

  /// Completes once the level is the one kept on this device, or one
  /// the person has just chosen.
  Future<void> get known => _known.future;

  /// Whether [known] has completed.
  bool get isKnown => _known.isCompleted;

  /// Moves to the option kept on this device.
  Future<void> load() async {
    value = await _store.read();
    _settle();
  }

  /// Records at [option] from now on, and keeps it for the next launch;
  /// answers whether the keystore took it. The log follows the choice
  /// even when it was not kept, as the theme does.
  Future<bool> choose(LogLevelOption option) {
    value = option;
    _settle();
    return _store.write(option);
  }

  void _settle() {
    if (!_known.isCompleted) _known.complete();
  }
}
