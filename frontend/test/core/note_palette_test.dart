import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/note_palette.dart';

/// The palette on its own: no widgets, because every answer here is a
/// decision made in `note_palette.dart` rather than a rendering of one.
void main() {
  group('a value this app ships comes from the table', () {
    for (final swatch in NotePalette.swatches) {
      test('${swatch.name} renders its own pair', () {
        check(
          NotePalette.surfaceOf(swatch.value, Brightness.light),
        ).equals(swatch.light);
        check(
          NotePalette.surfaceOf(swatch.value, Brightness.dark),
        ).equals(swatch.dark);
      });
    }

    test('and is found however it was spelled', () {
      // A writer that emitted lower case still gets Keep's own dark rather
      // than one derived from the light value.
      final coral = NotePalette.swatches.first;

      final found = NotePalette.surfaceOf(
        coral.value.toLowerCase(),
        Brightness.dark,
      );

      check(found).equals(coral.dark);
    });

    test('and the stored value is the light one, as #RRGGBB', () {
      for (final swatch in NotePalette.swatches) {
        check(
          swatch.value,
          because: swatch.name,
        ).equals(NotePalette.hexOf(swatch.light));
        check(
          RegExp(r'^#[0-9A-F]{6}$').hasMatch(swatch.value),
          because: swatch.name,
        ).isTrue();
      }
    });

    test('and no two swatches store the same value', () {
      // The table is keyed by what a record stores, so a duplicate would
      // make one of the two unreachable rather than fail loudly.
      final values = NotePalette.swatches.map((s) => s.value).toSet();

      check(values).length.equals(NotePalette.swatches.length);
    });
  });

  group('any other hex is derived', () {
    // Every hue an importer could send, not only the ones this app ships:
    // the derivation is the whole reason a foreign palette needs no
    // agreement with this one.
    final imported = <String>[
      '#123456',
      '#FFFF00',
      '#00FF00',
      '#FF00FF',
      '#010101',
      '#FFFFFF',
    ];

    test('light renders it verbatim', () {
      for (final hex in imported) {
        check(
          NotePalette.surfaceOf(hex, Brightness.light),
          because: hex,
        ).equals(NotePalette.parse(hex));
      }
    });

    test('dark keeps its hue and lands in the band the table occupies', () {
      for (final hex in imported) {
        final source = HSLColor.fromColor(NotePalette.parse(hex) ?? Colors.red);
        final derived = HSLColor.fromColor(
          NotePalette.surfaceOf(hex, Brightness.dark) ?? Colors.red,
        );

        check(derived.lightness, because: hex)
          ..isGreaterOrEqual(0.18)
          ..isLessOrEqual(0.30);
        // A grey has no meaningful hue to preserve, and HSL reports zero for
        // one; the two saturated cases are what this is about.
        if (source.saturation > 0) {
          check((derived.hue - source.hue).abs(), because: hex).isLessThan(2);
        }
      }
    });
  });

  group('anything else renders nothing, and throws nothing', () {
    // Colour is decoration. A value this build cannot read costs the note
    // its colour and nothing else -- not an exception, and not a hold.
    final unreadable = <String>[
      '',
      '#FFF',
      '#GGGGGG',
      'rgb(1 2 3)',
      'FAAFA8',
      '#FAAFA8FF',
      'coral',
    ];

    for (final brightness in Brightness.values) {
      test('in ${brightness.name}', () {
        check(NotePalette.surfaceOf(null, brightness)).isNull();
        for (final value in unreadable) {
          check(
            NotePalette.surfaceOf(value, brightness),
            because: '"$value"',
          ).isNull();
        }
      });
    }
  });
}
