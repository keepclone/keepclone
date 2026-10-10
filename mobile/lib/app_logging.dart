import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'log/kept_log.dart';

/// What `main()` calls first after the binding: the root listener, then
/// one `INFO` line from `Logger('main')` naming [appVersion] — where a
/// run starts when reading `logcat` or the log on the phone. [release],
/// [write] and [kept] are [setUpAppLogging]'s.
StreamSubscription<LogRecord> bootstrapLogging({
  required String appVersion,
  bool release = kReleaseMode,
  void Function(String line) write = _toLogcat,
  KeptLog? kept,
}) {
  final listening = setUpAppLogging(release: release, write: write, kept: kept);
  Logger('main').info('keepclone $appVersion starting');
  return listening;
}

/// Sets the root logger's level and the one listener every `Logger` in
/// this app writes through, once per process. Each record goes to two
/// places, each with its own threshold.
///
/// **`logcat`, with [debugPrint], in debug and release alike**, because
/// that is the line to `logcat` (tag `flutter`): the engine's print.
/// The developer library's `log` posts to the VM service instead, which
/// DevTools reads and `logcat` never sees, and a release build has no
/// service at all (`mobile/doc/slices/app/app.md`). A debug build
/// writes every level there; a release build writes [Level.INFO] and
/// above. [write] is where such a line goes, [debugPrint] unless a test
/// hands in its own.
///
/// **[kept], the log on the phone**, at the level the person chose,
/// whatever the build: "Everything" in a release build keeps `FINE`
/// lines that `logcat` does not show.
///
/// The root's level is the lower of the two thresholds, and follows the
/// person's choice as it moves, so a record neither place keeps is not
/// built at all. The answer is the listener, so a test can cancel it.
StreamSubscription<LogRecord> setUpAppLogging({
  bool release = kReleaseMode,
  void Function(String line) write = _toLogcat,
  KeptLog? kept,
}) {
  final logcat = release ? Level.INFO : Level.ALL;
  void follow() => Logger.root.level = switch (kept) {
    null => logcat,
    final kept => kept.threshold < logcat ? kept.threshold : logcat,
  };
  follow();
  kept?.choice.addListener(follow);
  return Logger.root.onRecord.listen((record) {
    if (record.level >= logcat) {
      write(_lineOf(record));
    }
    kept?.add(record);
  });
}

/// One record as one written line: level, logger and message, then the
/// error and the stack trace on lines of their own when it has them.
String _lineOf(LogRecord record) => [
  '${record.level.name} ${record.loggerName}: ${record.message}',
  ?record.error?.toString(),
  ?record.stackTrace?.toString().trimRight(),
].join('\n');

void _toLogcat(String line) => debugPrint(line);
