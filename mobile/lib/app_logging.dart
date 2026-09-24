import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

/// What `main()` calls first: the root listener, then one `INFO` line
/// from `Logger('main')` naming [appVersion] — where a run starts when
/// reading `logcat`. [release] and [write] are [setUpAppLogging]'s.
StreamSubscription<LogRecord> bootstrapLogging({
  required String appVersion,
  bool release = kReleaseMode,
  void Function(String line) write = _toLogcat,
}) {
  final listening = setUpAppLogging(release: release, write: write);
  Logger('main').info('keepclone $appVersion starting');
  return listening;
}

/// Sets the root logger's level and the one listener every `Logger` in
/// this app writes through, once per process.
///
/// **It writes with [debugPrint], in debug and release alike**, because
/// that is the line to `logcat` (tag `flutter`): the engine's print.
/// The developer library's `log` posts to the VM service instead, which
/// DevTools reads and `logcat` never sees, and a release build has no
/// service at all (`mobile/doc/slices/app/app.md`).
///
/// A debug build writes every level; a release build writes [Level.INFO]
/// and above. [write] is where a line goes, [debugPrint] unless a test
/// hands in its own; the answer is the listener, so a test can cancel
/// it.
StreamSubscription<LogRecord> setUpAppLogging({
  bool release = kReleaseMode,
  void Function(String line) write = _toLogcat,
}) {
  Logger.root.level = release ? Level.INFO : Level.ALL;
  return Logger.root.onRecord.listen((record) => write(_lineOf(record)));
}

/// One record as one written line: level, logger and message, then the
/// error and the stack trace on lines of their own when it has them.
String _lineOf(LogRecord record) => [
  '${record.level.name} ${record.loggerName}: ${record.message}',
  ?record.error?.toString(),
  ?record.stackTrace?.toString().trimRight(),
].join('\n');

void _toLogcat(String line) => debugPrint(line);
