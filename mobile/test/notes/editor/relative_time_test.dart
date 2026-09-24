import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/editor/relative_time.dart';

final _now = DateTime.utc(2031, 5, 17, 12);

/// What [relativeTime] says of the instant [elapsed] before [_now].
String _said(Duration elapsed) =>
    relativeTime(_now.subtract(elapsed).millisecondsSinceEpoch, _now);

void main() {
  group('under a minute, or ahead of the clock, is just now', () {
    test('59 seconds ago', () {
      check(_said(const Duration(seconds: 59))).equals('just now');
    });

    test('an instant in the future', () {
      check(_said(const Duration(hours: -3))).equals('just now');
    });
  });

  group('minutes, then hours, then days, each singular at one', () {
    test('60 seconds is one minute', () {
      check(_said(const Duration(seconds: 60))).equals('1 minute ago');
    });

    test('59 minutes is still minutes', () {
      check(_said(const Duration(minutes: 59))).equals('59 minutes ago');
    });

    test('60 minutes is one hour', () {
      check(_said(const Duration(minutes: 60))).equals('1 hour ago');
    });

    test('24 hours is one day', () {
      check(_said(const Duration(hours: 24))).equals('1 day ago');
    });

    test('two days is plural', () {
      check(_said(const Duration(days: 2))).equals('2 days ago');
    });
  });
}
