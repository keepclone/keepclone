import 'dart:async';

import 'package:logging/logging.dart';

import 'log_entry.dart';
import 'log_file.dart';
import 'log_level_choice.dart';

/// The second place a record goes, beside `logcat`: the log a person
/// reads and shares, at the level they chose.
///
/// `lib/app_logging.dart`'s root listener hands it every record; it
/// keeps the ones at or above [choice] and drops the rest.
///
/// **A record written before the level is known waits for it.** The
/// listener is set up before the keystore has answered, and the startup
/// line comes first; judged at the default, "Off" would still keep that
/// line on every launch. So until [LogLevelChoice.known] completes,
/// each record is held with the time it was written, and then kept only
/// if the level read keeps it.
final class KeptLog {
  KeptLog({
    required this.choice,
    required LogFile file,
    DateTime Function() now = DateTime.now,
  }) : _file = file,
       _now = now,
       _waiting = choice.isKnown ? null : [] {
    if (!choice.isKnown) {
      unawaited(choice.known.then((_) => _releaseWaiting()));
    }
  }

  /// What the person chose; the root logger's level follows it.
  final LogLevelChoice choice;
  final LogFile _file;
  final DateTime Function() _now;

  /// The records written before the level was known, oldest first;
  /// null once it is.
  List<(Level, LogEntry)>? _waiting;

  /// The lowest level kept now.
  Level get threshold => choice.value.level;

  /// Writes [record] to the file when it is at or above [threshold].
  /// Never throws: a write that fails is said in `logcat`.
  void add(LogRecord record) {
    final held = (record.level, LogEntry.of(record, _now()));
    final waiting = _waiting;
    if (waiting != null) {
      waiting.add(held);
      return;
    }
    _keep(held);
  }

  void _releaseWaiting() {
    final waiting = _waiting ?? const [];
    _waiting = null;
    waiting.forEach(_keep);
  }

  void _keep((Level, LogEntry) held) {
    final (level, entry) = held;
    if (level < threshold) return;
    unawaited(_file.add(entry));
  }
}
