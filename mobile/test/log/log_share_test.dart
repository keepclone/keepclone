import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/log/log_entry.dart';
import 'package:keepclone/log/log_share.dart';
import 'package:keepclone/log/log_text.dart';

/// The share sheet's Dart half: what the file it hands the platform
/// holds, and where it is written.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(ChannelLogShare.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory cache;
  late List<MethodCall> calls;

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('keepclone-cache-');
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await cache.delete(recursive: true);
  });

  ChannelLogShare share() => ChannelLogShare(
    appVersion: '0.1.0',
    coreVersion: () async => '0.2.0',
    directory: () async => cache,
    now: () => DateTime.utc(2026, 10, 10, 12),
  );

  LogEntry entry(String message, {String? error}) => LogEntry(
    time: '2026-10-10T14:00:00.000+02:00',
    level: 'WARNING',
    logger: 'core',
    message: message,
    error: error,
  );

  test('share hands the channel a text file with the header, oldest '
      'first', () async {
    await share().share([entry('first'), entry('second')]);

    check(calls.single.method).equals('share');
    final path = (calls.single.arguments as Map<Object?, Object?>)['path'];
    check(
      path,
    ).isA<String>().startsWith('${cache.path}/${ChannelLogShare.folder}/');
    final text = await File(path! as String).readAsString();
    final lines = text.split('\n');
    check(lines.take(5).toList()).deepEquals([
      'keepclone app log',
      'App version: 0.1.0',
      'Core version: 0.2.0',
      'Made: ${stampOf(DateTime.utc(2026, 10, 10, 12))}',
      noContentSentence,
    ]);
    check(lines.skip(6).take(2).toList()).deepEquals([
      '2026-10-10T14:00:00.000+02:00 WARNING core: first',
      '2026-10-10T14:00:00.000+02:00 WARNING core: second',
    ]);
  });

  test("an entry's error goes on indented lines under it", () {
    final text = entryText(entry('failed', error: 'Bad state\nsecond line'));

    check(text).equals(
      '2026-10-10T14:00:00.000+02:00 WARNING core: failed\n'
      '    Bad state\n'
      '    second line',
    );
  });

  test('a platform that cannot share is said to the caller', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'no_target');
    });

    await check(share().share([entry('only')])).throws<PlatformException>();
  });

  test('the copy a share wrote is removed when asked, and a second '
      'removal finds nothing to remove', () async {
    final sharing = share();
    await sharing.share([entry('only')]);
    final path = (calls.single.arguments as Map<Object?, Object?>)['path'];
    check(File(path! as String).existsSync()).isTrue();

    await sharing.forgetCopy();
    await sharing.forgetCopy();

    check(File(path as String).existsSync()).isFalse();
  });
}
