import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/app_version.dart';

void main() {
  test('the app version constant matches the one pubspec declares', () {
    final pubspec = File('pubspec.yaml').readAsLinesSync();
    final declared = pubspec.firstWhere((line) => line.startsWith('version:'));

    // `1.0.0+1` — the build number after the `+` is the store's counter and
    // says nothing about which code is running, so it is not part of this.
    final version = declared.split(':').last.trim().split('+').first;

    check(appVersion).equals(version);
  });
}
