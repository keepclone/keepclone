import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/util/relative_time.dart';

void main() {
  final now = DateTime.utc(2026, 8, 13, 12);

  String ago(Duration elapsed) => relativeTime(now.subtract(elapsed), now);

  test('anything under a minute is just now', () {
    check(ago(Duration.zero)).equals('just now');
    check(ago(const Duration(seconds: 59))).equals('just now');
  });

  test('minutes, hours and days each take over at their boundary', () {
    check(ago(const Duration(minutes: 1))).equals('1 minute ago');
    check(ago(const Duration(minutes: 59))).equals('59 minutes ago');
    check(ago(const Duration(hours: 1))).equals('1 hour ago');
    check(ago(const Duration(hours: 23))).equals('23 hours ago');
    check(ago(const Duration(days: 1))).equals('1 day ago');
    check(ago(const Duration(days: 8))).equals('8 days ago');
  });

  test('a timestamp from the future reads as just now', () {
    check(relativeTime(now.add(const Duration(hours: 2)), now)) //
        .equals('just now');
  });
}
