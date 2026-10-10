import 'dart:convert';

import 'package:logging/logging.dart';

/// One record as the log file keeps it: one JSON object on one line.
///
/// [time] is written with its UTC offset, so a log read in another time
/// zone, or after the clocks changed, still says when each line
/// happened where it happened.
final class LogEntry {
  const LogEntry({
    required this.time,
    required this.level,
    required this.logger,
    required this.message,
    this.error,
    this.stackTrace,
  });

  /// [record] as written at [now]. The error is kept through its
  /// `toString`, which for a core refusal names its case and none of
  /// its payload (`mobile/CLAUDE.md`, "Logging").
  factory LogEntry.of(LogRecord record, DateTime now) => LogEntry(
    time: stampOf(now),
    level: record.level.name,
    logger: record.loggerName,
    message: record.message,
    error: record.error?.toString(),
    stackTrace: record.stackTrace?.toString().trimRight(),
  );

  /// One line of the file; throws [FormatException] for a line this
  /// build did not write.
  factory LogEntry.parse(String line) {
    final fields = jsonDecode(line);
    if (fields is! Map<String, Object?>) {
      throw const FormatException('not a log entry');
    }
    final time = fields['time'];
    final level = fields['level'];
    final logger = fields['logger'];
    final message = fields['message'];
    if (time is! String ||
        level is! String ||
        logger is! String ||
        message is! String) {
      throw const FormatException('not a log entry');
    }
    return LogEntry(
      time: time,
      level: level,
      logger: logger,
      message: message,
      error: fields['error'] as String?,
      stackTrace: fields['stackTrace'] as String?,
    );
  }

  /// ISO 8601 with the offset, as [stampOf] writes it.
  final String time;

  /// `package:logging`'s level name: `FINE`, `INFO`, `WARNING`,
  /// `SEVERE` and the rest.
  final String level;
  final String logger;
  final String message;
  final String? error;
  final String? stackTrace;

  /// The instant [time] names; null for a stamp that does not parse,
  /// which no line this build wrote has.
  DateTime? get instant => DateTime.tryParse(time);

  /// The line the file keeps.
  String toLine() => jsonEncode({
    'time': time,
    'level': level,
    'logger': logger,
    'message': message,
    'error': ?error,
    'stackTrace': ?stackTrace,
  });
}

/// [at] in local time with its UTC offset, as ISO 8601:
/// `2026-10-10T14:03:22.123+02:00`.
String stampOf(DateTime at) {
  final local = at.toLocal();
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final minutes = offset.inMinutes.abs();
  final hours = '${minutes ~/ 60}'.padLeft(2, '0');
  final rest = '${minutes % 60}'.padLeft(2, '0');
  return '${local.toIso8601String()}$sign$hours:$rest';
}
