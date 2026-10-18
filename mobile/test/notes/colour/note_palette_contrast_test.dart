import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/app_theme.dart';
import 'package:keepclone/notes/colour/note_palette.dart';

/// WCAG's contrast ratio between two opaque colours.
double _contrast(Color one, Color other) {
  final lighter = one.computeLuminance();
  final darker = other.computeLuminance();
  final (high, low) = lighter > darker ? (lighter, darker) : (darker, lighter);
  return (high + 0.05) / (low + 0.05);
}

/// A colour as a record stores it, and what a failure names it by: its
/// swatch, or where it sits in the grid of imported colours.
typedef _Imported = ({String hex, String where});

/// The imported colours the claims are checked over.
///
/// Every hue 5 degrees apart, fully and half saturated, at source
/// lightnesses from dark to pale, plus the colours an importer is most
/// likely to send and the two ends. Each goes through the hex a record
/// stores, so a colour is reached the way an imported note reaches it.
Iterable<_Imported> _imported() sync* {
  for (var hue = 0; hue < 360; hue += 5) {
    for (final saturation in [1.0, 0.5]) {
      for (final lightness in [0.1, 0.25, 0.4, 0.5, 0.6, 0.75, 0.9]) {
        final source = HSLColor.fromAHSL(
          1,
          hue.toDouble(),
          saturation,
          lightness,
        ).toColor();
        final hex = NotePalette.hexOf(source);
        yield (
          hex: hex,
          where:
              'hue $hue, saturation $saturation, lightness $lightness '
              '($hex)',
        );
      }
    }
  }
  for (final hex in ['#0000FF', '#800080', '#000000', '#FFFFFF']) {
    yield (hex: hex, where: hex);
  }
}

/// The eleven, then every colour [_imported] checks.
Iterable<_Imported> _anyColour() sync* {
  for (final swatch in NotePalette.swatches) {
    yield (hex: swatch.value, where: swatch.name);
  }
  yield* _imported();
}

/// Where an imported colour starts before it is moved: as sent in
/// light, at lightness 0.20 in dark.
Color _start(String hex, ColorScheme colours) {
  final parsed = NotePalette.parse(hex)!;
  if (colours.brightness == Brightness.light) return parsed;
  return HSLColor.fromColor(parsed).withLightness(0.20).toColor();
}

double _onControl(Color fill, ColorScheme colours) =>
    _contrast(colours.onSurface, NotePalette.controlSurfaceOf(fill, colours));

/// What the colours [over] — by default the [_imported] ones — fail
/// [claim] with, one line each.
List<String> _misses(
  String? Function(_Imported colour) claim, [
  Iterable<_Imported>? over,
]) => [for (final colour in over ?? _imported()) ?claim(colour)];

/// The hue distance between two angles, the short way round.
double _hueApart(double one, double other) {
  final apart = (one - other).abs() % 360;
  return apart > 180 ? 360 - apart : apart;
}

/// What stays readable over a coloured note, and how far a colour from
/// outside the eleven moves for it.
///
/// Text on a note is `onSurface` on its fill, and the icon on a control
/// over it — the editor's pills and circles — is `onSurface` on
/// `controlSurfaceOf` the fill. The second is always the harder of the
/// two, since the control's step moves the fill toward the ink. On a
/// coloured note the editor's quiet readers draw the first pair too:
/// the checked section's heading, `List item`, a kept copy's line, and
/// the bare icons — boxes, handles, the `X`, the menu, the formatting
/// strip's marks — which owe only 3:1. A ticked row draws it under a
/// dim, the one text allowed below 4.5:1 (ADR-0033 r10), and is not
/// held here. A picture tile that is not drawn yet wears the same
/// surface and draws a broken glyph in `onSurface` on it, and so does a
/// card's play mark with its play glyph, so the pair has those readers
/// too.
///
/// The eleven paint Keep's table, and the step is as large as it may be
/// while every one of them keeps the icon clear of 4.5:1. Any other hex
/// keeps its hue and saturation and moves its lightness only as far as
/// it must for the icon to clear 4.5:1 (ADR-0033): from the colour as
/// sent in light, from 0.20 in dark. Both pairs are checked over every
/// hue in both of the app's schemes, and the move is checked to stop
/// where the colour starts to read.
void main() {
  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark),
  ]) {
    final colours = theme.colorScheme;

    test("in $name, the editor's pill and circle icons, a broken "
        "picture's glyph and a card's play mark over every swatch clear "
        "4.5:1", () {
      for (final swatch in NotePalette.swatches) {
        final fill = NotePalette.surfaceOf(swatch.value, colours)!;
        final control = NotePalette.controlSurfaceOf(fill, colours);

        final ratio = _contrast(colours.onSurface, control);

        check(
          because: '${swatch.name} at ${ratio.toStringAsFixed(2)}:1',
          ratio,
        ).isGreaterOrEqual(4.5);
      }
    });

    test("in $name, every swatch paints Keep's own value", () {
      final light = colours.brightness == Brightness.light;

      final painted = [
        for (final swatch in NotePalette.swatches)
          NotePalette.surfaceOf(swatch.value, colours),
      ];

      check(painted).deepEquals([
        for (final swatch in NotePalette.swatches)
          light ? swatch.light : swatch.dark,
      ]);
    });

    test("in $name, text and the editor's quiet readers on a note of any "
        'colour, the eleven or imported, clear 4.5:1', () {
      final misses = _misses((colour) {
        final fill = NotePalette.surfaceOf(colour.hex, colours)!;
        final ratio = _contrast(colours.onSurface, fill);
        if (ratio >= 4.5) return null;
        return '${colour.where} at ${ratio.toStringAsFixed(2)}:1';
      }, _anyColour());

      check(misses).isEmpty();
    });

    test('in $name, an icon on a control over any imported colour clears '
        '4.5:1', () {
      final misses = _misses((colour) {
        final fill = NotePalette.surfaceOf(colour.hex, colours)!;
        final ratio = _onControl(fill, colours);
        if (ratio >= 4.5) return null;
        return '${colour.where} at ${ratio.toStringAsFixed(2)}:1';
      });

      check(misses).isEmpty();
    });

    test('in $name, an imported colour that moves keeps its hue and '
        'saturation, and stops within 0.01 of where it starts to read', () {
      final toward = colours.brightness == Brightness.light ? -0.01 : 0.01;

      final misses = _misses((colour) {
        final start = _start(colour.hex, colours);
        final fill = NotePalette.surfaceOf(colour.hex, colours)!;
        if (fill == start) return null;
        final source = HSLColor.fromColor(start);
        final moved = HSLColor.fromColor(fill);
        final back = source.withLightness(moved.lightness + toward).toColor();
        final hue = _hueApart(source.hue, moved.hue);
        final saturation = (source.saturation - moved.saturation).abs();
        final behind = _onControl(back, colours);
        if (hue <= 2 && saturation <= 0.02 && behind < 4.5) return null;
        return '${colour.where}: hue off by ${hue.toStringAsFixed(1)}, '
            'saturation by ${saturation.toStringAsFixed(3)}, 0.01 back '
            'at ${behind.toStringAsFixed(2)}:1';
      });

      check(misses).isEmpty();
    });
  }

  final light = AppTheme.light.colorScheme;
  final dark = AppTheme.dark.colorScheme;

  test('in light, an imported colour that already reads paints exactly '
      'as sent', () {
    for (final hex in ['#FFFF00', '#CDE7FF']) {
      check(
        because: hex,
        NotePalette.surfaceOf(hex, light),
      ).equals(NotePalette.parse(hex));
    }
  });

  test('in light, an imported blue too dark to read is lifted to a '
      'lighter blue', () {
    final fill = NotePalette.surfaceOf('#0000FF', light)!;

    final painted = HSLColor.fromColor(fill);
    check(painted.hue).isCloseTo(240, 2);
    check(painted.lightness).isGreaterThan(0.5);
  });

  test('in dark, an imported hue that reads at 0.20 paints at 0.20', () {
    final blue = NotePalette.parse('#0000FF')!;

    final fill = NotePalette.surfaceOf('#0000FF', dark);

    check(fill).equals(HSLColor.fromColor(blue).withLightness(0.20).toColor());
  });
}
