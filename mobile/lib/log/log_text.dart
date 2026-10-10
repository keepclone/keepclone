import 'log_entry.dart';

/// The sentence every shared log opens with, so whoever receives it
/// knows what it does not hold.
const noContentSentence =
    'This log holds no note content: no note text, title, checklist '
    'item, label name or device name, and no secret.';

/// The log as a person sends it: a header, then one entry per line,
/// oldest first, as a mail or a chat reads from the top down.
///
/// [entries] are oldest first, as [LogFile.entries] answers them.
/// [madeAt] is when the text was made, with its UTC offset.
String logText({
  required List<LogEntry> entries,
  required String appVersion,
  required String coreVersion,
  required DateTime madeAt,
}) {
  final lines = [
    'keepclone app log',
    'App version: $appVersion',
    'Core version: $coreVersion',
    'Made: ${stampOf(madeAt)}',
    noContentSentence,
    '',
    for (final entry in entries) entryText(entry),
  ];
  return '${lines.join('\n')}\n';
}

/// One entry as text: its time, level, logger and message, then its
/// error and stack trace indented on lines of their own.
String entryText(LogEntry entry) => [
  '${entry.time} ${entry.level} ${entry.logger}: ${entry.message}',
  ?_indented(entry.error),
  ?_indented(entry.stackTrace),
].join('\n');

String? _indented(String? text) =>
    text?.split('\n').map((line) => '    $line').join('\n');
