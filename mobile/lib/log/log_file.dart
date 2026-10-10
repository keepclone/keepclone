import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'log_entry.dart';

/// What the log screen reads and clears. An interface so the screen can
/// be tested without a file.
abstract interface class LogStore {
  /// Every entry kept, oldest first. Throws when the file cannot be
  /// read.
  Future<List<LogEntry>> entries();

  /// Empties the log; the next entry starts it again. Throws when the
  /// file cannot be written.
  Future<void> clear();
}

/// The log on this phone: one file of JSON lines, at most [maxBytes]
/// and nothing older than [maxAge].
///
/// **Every operation runs in the order it was asked**, one at a time,
/// so two records added together land as two whole lines, and a read
/// sees every add asked before it.
///
/// **An add never throws into its caller.** It is called from the root
/// logger's listener, under every `Logger` in the app; a write that
/// fails is written to [onFailure] — `logcat` — and the record is lost
/// from the file only.
///
/// The caps are kept when the file opens and after an add that took it
/// past [maxBytes]: the oldest entries go until what is left fills at
/// most three quarters of it, so the file is not rewritten on every add
/// once it is full.
final class LogFile implements LogStore {
  LogFile(
    Future<File> file, {
    DateTime Function() now = DateTime.now,
    this.maxBytes = 5 * 1024 * 1024,
    this.maxAge = const Duration(days: 30),
    void Function(String line) onFailure = _toLogcat,
  }) : _file = file,
       _now = now,
       _onFailure = onFailure {
    _tail = _quietly('open', () async => _trim(await _file));
  }

  final Future<File> _file;
  final DateTime Function() _now;
  final void Function(String line) _onFailure;

  /// The largest the file may grow before its oldest entries go.
  final int maxBytes;

  /// The oldest an entry may be before it goes.
  final Duration maxAge;

  /// The last operation asked for; the next runs after it.
  late Future<void> _tail;

  /// Appends [entry]. Completes when it is written, or when writing it
  /// failed and the failure went to `logcat`.
  Future<void> add(LogEntry entry) {
    _tail = _tail.then(
      (_) => _quietly('a write', () async {
        final file = await _file;
        await file.writeAsString(
          '${entry.toLine()}\n',
          mode: FileMode.append,
          flush: true,
        );
        if (await file.length() > maxBytes) {
          await _trim(file);
        }
      }),
    );
    return _tail;
  }

  @override
  Future<List<LogEntry>> entries() =>
      _inTurn(() async => _kept(await _readAll(await _file)));

  @override
  Future<void> clear() => _inTurn(() async {
    final file = await _file;
    await file.writeAsString('', flush: true);
  });

  /// Runs [operation] after every one asked before it, and answers its
  /// result or its error; the queue goes on either way.
  Future<T> _inTurn<T>(Future<T> Function() operation) {
    final done = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        done.complete(await operation());
      } on Object catch (error, stackTrace) {
        done.completeError(error, stackTrace);
      }
    });
    return done.future;
  }

  Future<void> _quietly(String what, Future<void> Function() operation) async {
    try {
      await operation();
    } on Object catch (error) {
      _onFailure('WARNING LogFile: $what to the log file failed: $error');
    }
  }

  /// Drops what is older than [maxAge], then the oldest of the rest
  /// until what is left fits three quarters of [maxBytes], and writes
  /// what is left back through a file beside it, so a stop halfway
  /// leaves the old file whole.
  Future<void> _trim(File file) async {
    if (!await file.exists()) return;
    final all = await _readAll(file);
    final kept = _newestWithin(_kept(all), maxBytes * 3 ~/ 4);
    if (kept.length == all.length) return;
    final replacement = File('${file.path}.trimmed');
    await replacement.writeAsString(
      kept.map((entry) => '${entry.toLine()}\n').join(),
      flush: true,
    );
    await replacement.rename(file.path);
  }

  /// The entries younger than [maxAge]. One whose time does not read
  /// goes too: no line this build writes has one.
  List<LogEntry> _kept(List<LogEntry> entries) {
    final oldest = _now().subtract(maxAge);
    return entries
        .where((entry) => entry.instant?.isAfter(oldest) ?? false)
        .toList(growable: false);
  }

  static Future<List<LogEntry>> _readAll(File file) async {
    if (!await file.exists()) return const [];
    final lines = await file.readAsLines();
    return [for (final line in lines) ?_parsed(line)];
  }

  /// A line that does not read — the tail of a write cut off by a stop
  /// — is skipped rather than failing the whole read.
  static LogEntry? _parsed(String line) {
    if (line.isEmpty) return null;
    try {
      return LogEntry.parse(line);
    } on FormatException {
      return null;
    }
  }
}

/// The newest of [entries], oldest first, whose lines fit [bytes].
List<LogEntry> _newestWithin(List<LogEntry> entries, int bytes) {
  var size = 0;
  var start = entries.length;
  while (start > 0) {
    final next = _bytesOf(entries[start - 1]);
    if (size + next > bytes) break;
    size += next;
    start--;
  }
  return entries.sublist(start);
}

/// The bytes an entry's line takes in the file, its newline included.
int _bytesOf(LogEntry entry) => utf8.encode(entry.toLine()).length + 1;

void _toLogcat(String line) => debugPrint(line);
