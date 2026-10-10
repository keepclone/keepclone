import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/log/log_entry.dart';
import 'package:keepclone/log/log_file.dart';

/// The log file over a real file in a temporary directory: the order
/// writes land in, the two caps, and what a failure does.
void main() {
  late Directory directory;
  late File file;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('keepclone-log-');
    file = File('${directory.path}/app_log.jsonl');
  });

  tearDown(() => directory.delete(recursive: true));

  final now = DateTime.utc(2026, 10, 10, 12);

  LogFile logFile({int? maxBytes, List<String>? failures}) => LogFile(
    Future.value(file),
    now: () => now,
    maxBytes: maxBytes ?? 5 * 1024 * 1024,
    onFailure: failures?.add ?? (_) {},
  );

  LogEntry entry(String message, {DateTime? at}) => LogEntry(
    time: stampOf(at ?? now),
    level: 'INFO',
    logger: 'test',
    message: message,
  );

  test('the caps are 5 MB and 30 days', () {
    final log = LogFile(Future.value(file));

    check(log.maxBytes).equals(5 * 1024 * 1024);
    check(log.maxAge).equals(const Duration(days: 30));
  });

  test(
    'two writes started together land as two whole lines, in order',
    () async {
      final log = logFile();
      final long = 'x' * 200000;

      await Future.wait([
        log.add(entry('first $long')),
        log.add(entry('second')),
      ]);

      final lines = await file.readAsLines();
      check(lines).length.equals(2);
      final read = await log.entries();
      check(
        read.map((it) => it.message.split(' ').first).toList(),
      ).deepEquals(['first', 'second']);
    },
  );

  test('past its size the oldest records go, and the newest stay', () async {
    final log = logFile(maxBytes: 2000);

    for (var number = 0; number < 40; number++) {
      await log.add(entry('record $number'));
    }

    check(await file.length()).isLessOrEqual(2000);
    final read = await log.entries();
    check(read.last.message).equals('record 39');
    check(read.first.message).not((it) => it.equals('record 0'));
  });

  test('records older than 30 days go when the file opens', () async {
    final old = entry('a month and a day ago', at: now.subtract(_days(31)));
    final recent = entry('a day ago', at: now.subtract(_days(1)));
    await file.writeAsString('${old.toLine()}\n${recent.toLine()}\n');

    final log = logFile();

    check(
      (await log.entries()).map((it) => it.message).toList(),
    ).deepEquals(['a day ago']);
    check(await file.readAsLines()).length.equals(1);
  });

  test('a cleared log is empty and takes the next record', () async {
    final log = logFile();
    await log.add(entry('before'));

    await log.clear();
    final cleared = await log.entries();
    await log.add(entry('after'));

    check(cleared).isEmpty();
    check(
      (await log.entries()).map((it) => it.message).toList(),
    ).deepEquals(['after']);
  });

  test('a write that fails is said to logcat and never thrown', () async {
    final failures = <String>[];
    final log = LogFile(
      Future.error(const FileSystemException('no directory')),
      onFailure: failures.add,
    );

    await log.add(entry('lost'));

    check(failures).isNotEmpty();
    check(failures.last).contains('no directory');
  });

  test('a line cut off by a stop is skipped, not the whole log', () async {
    await file.writeAsString('${entry('whole').toLine()}\n{"time":"20');

    final read = await logFile().entries();

    check(read.map((it) => it.message).toList()).deepEquals(['whole']);
  });

  test('a time is written with its UTC offset', () {
    final stamp = stampOf(DateTime.utc(2026, 10, 10, 12));

    check(stamp).matchesPattern(RegExp(r'[+-]\d\d:\d\d$'));
    check(DateTime.parse(stamp)).equals(DateTime.utc(2026, 10, 10, 12));
  });
}

Duration _days(int days) => Duration(days: days);
