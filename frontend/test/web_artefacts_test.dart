import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// The one thing that fails when `web/sqlite3.wasm` and `web/drift_worker.js`
/// stop matching the packages that load them.
///
/// Neither file is built here and nothing else looks at them: `flutter test`
/// opens a `NativeDatabase` and `flutter build web` only copies them, so a
/// `pub upgrade` of drift or sqlite3 leaves a tree that compiles, tests
/// green, and a browser that cannot open its database. `web/artefacts.lock`
/// records which release each file came from, and this puts that record to
/// the two places it could go stale: the packages, and the bytes.
void main() {
  late Map<String, Map<String, String>> artefacts;
  late String lock;

  setUp(() {
    artefacts = _readArtefacts(File('web/artefacts.lock').readAsStringSync());
    lock = File('pubspec.lock').readAsStringSync();
  });

  test('the record covers both files the web database opens through', () {
    check(artefacts.keys).unorderedEquals(['sqlite3.wasm', 'drift_worker.js']);
  });

  test('each file is still the one its record hashed', () {
    for (final MapEntry(key: name, value: artefact) in artefacts.entries) {
      final bytes = File('web/$name').readAsBytesSync();
      check(
        because: '$name is not the file artefacts.lock recorded',
        sha256.convert(bytes).toString(),
      ).equals(artefact['sha256']!);
    }
  });

  test('neither package has moved past the artefact it is read by', () {
    for (final MapEntry(key: name, value: artefact) in artefacts.entries) {
      final package = artefact['package']!;
      check(
        because:
            'pubspec.lock has $package at a version web/$name was not taken '
            'from. Take the file from that version\'s release, put its '
            'sha256 in web/artefacts.lock, and see the trap on '
            'doc/architecture/persistence.md.',
        _lockedVersion(lock, package),
      ).equals(artefact['version']!);
    }
  });

  test('each record names the release its own version came from', () {
    for (final artefact in artefacts.values) {
      check(artefact['release']!).contains(artefact['version']!);
    }
  });
}

/// `web/artefacts.lock`, which is a name, then indented `key: value` lines.
///
/// Read by hand rather than with a YAML parser: this file exists so that a
/// check can be run without adding a dependency to run it with, and it is
/// four keys.
Map<String, Map<String, String>> _readArtefacts(String text) {
  final artefacts = <String, Map<String, String>>{};
  Map<String, String>? current;
  for (final line in const LineSplitter().convert(text)) {
    if (line.trim().isEmpty || line.startsWith('#')) continue;
    if (!line.startsWith(' ')) {
      current = artefacts[line.trim().replaceAll(':', '')] = {};
      continue;
    }
    final colon = line.indexOf(':');
    current![line.substring(0, colon).trim()] = line
        .substring(colon + 1)
        .trim();
  }
  return artefacts;
}

/// What `pubspec.lock` resolved [package] to.
String _lockedVersion(String lock, String package) {
  final entry = RegExp(
    '\\n  $package:\\n(?:.*\\n)*?    version: "([^"]+)"',
  ).firstMatch(lock);
  if (entry == null) throw StateError('pubspec.lock has no $package');
  return entry.group(1)!;
}
