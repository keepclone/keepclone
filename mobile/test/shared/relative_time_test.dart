import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/shared/relative_time.dart';

final _now = DateTime.utc(2031, 5, 17, 12);

/// What [relativeTime] says of the instant [elapsed] before [_now].
String _said(Duration elapsed) => relativeTime(_now.subtract(elapsed), _now);

/// Noon, local: a date said of an instant near it is the same day on a
/// host in any time zone.
final _localNow = DateTime(2031, 5, 17, 12);

/// What [relativeTimeOrDate] says of [when], against [_localNow].
String _saidOf(DateTime when) => relativeTimeOrDate(when, _localNow);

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

  group('under a week the words, from a week on the local date', () {
    test('six days and 23 hours still says how long ago', () {
      final when = _localNow.subtract(const Duration(days: 6, hours: 23));

      check(_saidOf(when)).equals('6 days ago');
    });

    test('seven days says the month and the day', () {
      final when = _localNow.subtract(const Duration(days: 7));

      check(_saidOf(when)).equals('May 10');
    });

    test('earlier in the same year has no year', () {
      check(_saidOf(DateTime(2031, 1, 2, 12))).equals('Jan 2');
    });

    test('another year carries its year', () {
      check(_saidOf(DateTime(2030, 12, 31, 12))).equals('Dec 31, 2030');
    });

    test('an instant in the future is just now', () {
      final when = _localNow.add(const Duration(days: 30));

      check(_saidOf(when)).equals('just now');
    });
  });

  group('a date is the local calendar day, whatever zone it came in', () {
    // Only a host off UTC can tell the two days apart: east of it the
    // stamp just after local midnight is the day before in UTC, west of
    // it the one just before local midnight is the day after.
    test('a UTC instant just after local midnight', () {
      final when = DateTime(2031, 5, 10, 0, 30).toUtc();

      check(_saidOf(when)).equals('May 10');
    });

    test('a UTC instant just before local midnight', () {
      final when = DateTime(2031, 5, 9, 23, 30).toUtc();

      check(_saidOf(when)).equals('May 9');
    });

    test('a UTC instant just after local new year is said in the new year', () {
      final when = DateTime(2031, 1, 1, 0, 30).toUtc();

      check(_saidOf(when)).equals('Jan 1');
    });
  });
}
