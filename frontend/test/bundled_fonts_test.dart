import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// The one thing that fails when the app stops bundling the face it draws
/// with.
///
/// Nothing else can see it: a widget test renders with the test font, and
/// the asset manifest the web engine reads only exists after a web build.
/// Drop the `fonts:` entry or swap a file and the tree still compiles, the
/// suite still passes, and a browser goes back to fetching Roboto from
/// `fonts.gstatic.com` on every cold load
/// (`doc/architecture/typography.md`). `fonts/fonts.lock` records where the
/// faces came from, and this puts that record to the two places it could go
/// stale: the bytes, and the declaration that ships them.
void main() {
  late Map<String, Map<String, String>> fonts;
  late String pubspec;

  setUp(() {
    fonts = _readLock(File('fonts/fonts.lock').readAsStringSync());
    pubspec = File('pubspec.yaml').readAsStringSync();
  });

  test('the record covers the three faces and the licence', () {
    check(fonts.keys).unorderedEquals([
      'Roboto-Regular.ttf',
      'Roboto-Medium.ttf',
      'Roboto-Bold.ttf',
      'OFL.txt',
    ]);
  });

  test('each file is still the one its record hashed', () {
    for (final MapEntry(key: name, value: font) in fonts.entries) {
      final bytes = File('fonts/$name').readAsBytesSync();
      check(
        because: '$name is not the file fonts.lock recorded',
        sha256.convert(bytes).toString(),
      ).equals(font['sha256']!);
    }
  });

  test('each record names the release its own version came from', () {
    for (final font in fonts.values) {
      check(font['release']!).contains(font['version']!);
    }
  });

  test('the manifest declares the family the engine looks for', () {
    check(
      because:
          'pubspec.yaml must declare a font family named Roboto: that name '
          'in the asset manifest is what stops the web engine downloading '
          'the face from fonts.gstatic.com',
      pubspec,
    ).contains('- family: Roboto');
    for (final name in fonts.keys.where((name) => name.endsWith('.ttf'))) {
      check(pubspec).contains('- asset: fonts/$name');
    }
  });

  test('the licence ships inside the build', () {
    check(
      because: 'the OFL travels with the font, so it has to be an asset',
      pubspec,
    ).contains('- fonts/OFL.txt');
  });
}

/// `fonts/fonts.lock`, which is a name, then indented `key: value` lines.
///
/// Read by hand rather than with a YAML parser, for the reason
/// `web_artefacts_test.dart` reads its own record that way: the check exists
/// so it can run without a dependency to run it with.
Map<String, Map<String, String>> _readLock(String text) {
  final fonts = <String, Map<String, String>>{};
  Map<String, String>? current;
  for (final line in const LineSplitter().convert(text)) {
    if (line.trim().isEmpty || line.startsWith('#')) continue;
    if (!line.startsWith(' ')) {
      current = fonts[line.trim().replaceAll(':', '')] = {};
      continue;
    }
    final colon = line.indexOf(':');
    current![line.substring(0, colon).trim()] = line
        .substring(colon + 1)
        .trim();
  }
  return fonts;
}
