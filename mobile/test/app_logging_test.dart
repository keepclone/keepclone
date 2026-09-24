import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/app_logging.dart';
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

void main() {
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
