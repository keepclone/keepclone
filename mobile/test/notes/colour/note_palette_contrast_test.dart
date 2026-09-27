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

/// Every fully saturated hue, 5 degrees apart, paired with the dark a
/// note stored with it paints.
///
/// Fully saturated at HSL lightness 0.5 is the worst an importer can
/// send: the lightest dark the derivation can produce is the fully
/// saturated yellow's, at hue 60, which the grid lands on (away from
/// yellow, saturation can darken a fill instead). The
/// colour goes through the hex a record stores, so the derivation is
/// reached the way an imported note reaches it.
Iterable<(int, Color)> _derivedDarks() sync* {
  for (var hue = 0; hue < 360; hue += 5) {
    final source = HSLColor.fromAHSL(1, hue.toDouble(), 1, 0.5).toColor();
    final stored = NotePalette.hexOf(source);
    yield (hue, NotePalette.surfaceOf(stored, Brightness.dark)!);
  }
}

/// The hues at which an icon on a control over a derived dark misses
/// 4.5:1, a known miss.
///
/// The derived lightness was chosen for text on the note's fill, and the
/// control's rung lifts that fill toward `onSurface`: over yellows, which
/// sit closest to the limit, the one rung costs what the fill had to
/// spare. Measured in dark: 55 at 4.47:1, 60 at 4.12, 65 at 4.22, 70 at
/// 4.33, 75 at 4.43; 80 clears at 4.51. Which colour moves is not yet
/// decided, so the set describes today rather than a tolerance: a hue
/// in it that starts clearing fails the test until it is removed.
const _knownControlMisses = {55, 60, 65, 70, 75};

/// Two claims about what stays readable over a coloured note.
///
/// The icon on a control over a coloured note is `onSurface` on
/// `controlSurfaceOf`, and the step is as large as it may be while that
/// icon stays readable: the claim is checked over the app's own two
/// schemes, for every swatch a note can wear. The pair has a second
/// reader: a picture tile that is not drawn yet wears the same surface,
/// and a broken one draws its glyph in `onSurface` on it, so a step
/// that grows past the ceiling costs that glyph too.
///
/// A colour outside the swatches paints a dark derived at a fixed
/// lightness, which is the largest at which `onSurface` still clears
/// 4.5:1 over every hue (ADR-0033): that is checked in dark over every
/// hue, and so is the control over it. Light paints such a colour as it
/// is, and no rule bounds it there.
void main() {
  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark),
  ]) {
    final colours = theme.colorScheme;
    test("in $name, an icon on a control, and a broken picture's glyph, "
        'over every swatch clear 4.5:1', () {
      for (final swatch in NotePalette.swatches) {
        final fill = NotePalette.surfaceOf(swatch.value, colours.brightness)!;
        final control = NotePalette.controlSurfaceOf(fill, colours);

        final ratio = _contrast(colours.onSurface, control);

        check(
          because: '${swatch.name} at ${ratio.toStringAsFixed(2)}:1',
          ratio,
        ).isGreaterOrEqual(4.5);
      }
    });
  }

  final dark = AppTheme.dark.colorScheme;

  test('in dark, text on a note of any imported colour clears 4.5:1', () {
    for (final (hue, fill) in _derivedDarks()) {
      final ratio = _contrast(dark.onSurface, fill);

      check(
        because: 'hue $hue at ${ratio.toStringAsFixed(2)}:1',
        ratio,
      ).isGreaterOrEqual(4.5);
    }
  });

  test('in dark, an icon on a control over any imported colour clears '
      '4.5:1, but for the known miss, which still misses', () {
    for (final (hue, fill) in _derivedDarks()) {
      final control = NotePalette.controlSurfaceOf(fill, dark);

      final ratio = _contrast(dark.onSurface, control);

      final reading = 'hue $hue at ${ratio.toStringAsFixed(2)}:1';
      if (_knownControlMisses.contains(hue)) {
        check(
          because: '$reading clears: drop it from the known miss',
          ratio,
        ).isLessThan(4.5);
      } else {
        check(because: reading, ratio).isGreaterOrEqual(4.5);
      }
    }
  });
}
