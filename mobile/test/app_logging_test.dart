import 'dart:async';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/app_logging.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_log_lines.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/log/kept_log.dart';
import 'package:keepclone/log/log_file.dart';
import 'package:keepclone/log/log_level_choice.dart';
import 'package:logging/logging.dart';

/// Sets the root up as `main()` does, writing into a list instead of
/// logcat, and puts the root back as the next test expects it.
List<String> _written({required bool release}) {
  final lines = <String>[];
  final levelBefore = Logger.root.level;
  final listening = setUpAppLogging(release: release, write: lines.add);
  addTearDown(() {
    Logger.root.level = levelBefore;
    return listening.cancel();
  });
  return lines;
}

/// Both places a record goes, as `main()` sets them up: `logcat` into
/// [logcat], and the log on the phone into a file in a temporary
/// directory, at [option].
final class _BothPlaces {
  _BothPlaces._(this.logcat, this.choice, this.file);

  static Future<_BothPlaces> setUp({
    required bool release,
    required LogLevelOption option,
  }) async {
    final directory = await Directory.systemTemp.createTemp('keepclone-');
    addTearDown(() => directory.delete(recursive: true));
    final file = LogFile(Future.value(File('${directory.path}/log.jsonl')));
    final choice = LogLevelChoice(const LogLevelStore(_NoKeystore()));
    await choice.choose(option);
    final logcat = <String>[];
    final levelBefore = Logger.root.level;
    final listening = setUpAppLogging(
      release: release,
      write: logcat.add,
      kept: KeptLog(choice: choice, file: file),
    );
    addTearDown(() {
      Logger.root.level = levelBefore;
      return listening.cancel();
    });
    return _BothPlaces._(logcat, choice, file);
  }

  final List<String> logcat;
  final LogLevelChoice choice;
  final LogFile file;

  /// What the file holds, as `LEVEL logger: message`, once every write
  /// asked for so far has landed.
  Future<List<String>> kept() async => [
    for (final entry in await file.entries())
      '${entry.level} ${entry.logger}: ${entry.message}',
  ];
}

void main() {
  group('the log on the phone', () {
    test('"Everything" in a release build keeps fine lines, which logcat '
        'does not show', () async {
      final places = await _BothPlaces.setUp(
        release: true,
        option: LogLevelOption.everything,
      );

      Logger('main').fine('fine detail');
      Logger('main').info('started');

      check(
        await places.kept(),
      ).deepEquals(['FINE main: fine detail', 'INFO main: started']);
      check(places.logcat).deepEquals(['INFO main: started']);
    });

    test('a record below the chosen level is not kept', () async {
      final places = await _BothPlaces.setUp(
        release: false,
        option: LogLevelOption.warningsAndErrors,
      );

      Logger('main').info('started');
      Logger('main').warning('slow');

      check(await places.kept()).deepEquals(['WARNING main: slow']);
      check(places.logcat).length.equals(2);
    });

    test('"Off" keeps nothing, and logcat still has its lines', () async {
      final places = await _BothPlaces.setUp(
        release: true,
        option: LogLevelOption.off,
      );

      Logger('main').severe('failed');

      check(await places.kept()).isEmpty();
      check(places.logcat).deepEquals(['SEVERE main: failed']);
    });

    test('the root follows the choice as it moves', () async {
      final places = await _BothPlaces.setUp(
        release: true,
        option: LogLevelOption.information,
      );
      check(Logger.root.level).equals(Level.INFO);

      await places.choice.choose(LogLevelOption.everything);

      check(Logger.root.level).equals(Level.ALL);
    });

    test('a record written before the level is read waits for it', () async {
      final directory = await Directory.systemTemp.createTemp('keepclone-');
      addTearDown(() => directory.delete(recursive: true));
      final file = LogFile(Future.value(File('${directory.path}/log.jsonl')));
      final levelBefore = Logger.root.level;
      final kept = <String, List<String>>{};
      for (final stored in ['off', 'information']) {
        final choice = LogLevelChoice(LogLevelStore(_Holding(stored)));
        final listening = setUpAppLogging(
          release: true,
          write: (_) {},
          kept: KeptLog(choice: choice, file: file),
        );

        Logger('main').info('starting under $stored');
        await choice.load();
        await listening.cancel();
        kept[stored] = [for (final it in await file.entries()) it.message];
      }
      Logger.root.level = levelBefore;

      check(kept['off']!).isEmpty();
      check(kept['information']!).deepEquals(['starting under information']);
    });

    test('a refusal that carries a label name is kept without it', () async {
      final places = await _BothPlaces.setUp(
        release: true,
        option: LogLevelOption.everything,
      );
      const refused = CoreRefused(
        Failure.labelNameInUse(name: 'Tax 2026 receipts', labelId: 'l7'),
      );

      Logger('LabelsScreen').warning('a rename was refused', refused);

      final kept = await places.file.entries();
      check(kept.single.error).equals('CoreRefused(Failure_LabelNameInUse)');
      check(places.logcat.single).not((it) => it.contains('Tax 2026'));
    });

    test("a line the core raises is kept at the core's level", () async {
      final places = await _BothPlaces.setUp(
        release: true,
        option: LogLevelOption.information,
      );
      final events = StreamController<CoreEvent>();
      final forwarded = forwardCoreLines(events.stream).asFuture<void>();

      events.add(
        const CoreEvent.logged(
          level: LogLevel.warning,
          line: 'Notes sync: the server is not answering right now (HTTP 503)',
        ),
      );
      events.add(const CoreEvent.statusChanged());
      await events.close();
      await forwarded;

      check(await places.kept()).deepEquals([
        'WARNING core: Notes sync: the server is not answering right now '
            '(HTTP 503)',
      ]);
    });
  });

  test('the bootstrap sets the listener up and writes the startup line '
      'through it', () {
    final lines = <String>[];
    final levelBefore = Logger.root.level;
    final listening = bootstrapLogging(
      appVersion: '0.1.0',
      release: true,
      write: lines.add,
    );
    addTearDown(() {
      Logger.root.level = levelBefore;
      return listening.cancel();
    });

    check(lines).deepEquals(['INFO main: keepclone 0.1.0 starting']);
  });

  test('a record is written with its level, its logger and its message', () {
    final lines = _written(release: false);

    Logger('BlobImage').info('a line');

    check(lines).deepEquals(['INFO BlobImage: a line']);
  });

  test('a record with an error writes the error and the stack trace on '
      'their own lines', () {
    final lines = _written(release: false);
    final stackTrace = StackTrace.fromString('#0 somewhere');

    Logger('NotePictures').severe('failed', StateError('closed'), stackTrace);

    check(lines).deepEquals([
      'SEVERE NotePictures: failed\n'
          'Bad state: closed\n'
          '#0 somewhere',
    ]);
  });

  test('a debug build writes every level', () {
    final lines = _written(release: false);

    Logger('main').finest('fine detail');

    check(lines).deepEquals(['FINEST main: fine detail']);
  });

  test('a release build writes nothing below info', () {
    final lines = _written(release: true);

    Logger('main').fine('fine detail');
    Logger('main').info('started');

    check(lines).deepEquals(['INFO main: started']);
  });
}

/// A keystore whose every read answers [held].
final class _Holding implements ShellSecureStore {
  const _Holding(this.held);

  final String held;

  @override
  Future<StoreEntry> read(String name) async => StoreEntry.value(value: held);

  @override
  Future<StoreWrite> write(String name, String value) async =>
      const StoreWrite.done();

  @override
  Future<StoreWrite> remove(String name) async => const StoreWrite.done();
}

/// A keystore that keeps every write and holds nothing to read.
final class _NoKeystore implements ShellSecureStore {
  const _NoKeystore();

  @override
  Future<StoreEntry> read(String name) async => const StoreEntry.value();

  @override
  Future<StoreWrite> write(String name, String value) async =>
      const StoreWrite.done();

  @override
  Future<StoreWrite> remove(String name) async => const StoreWrite.done();
}
