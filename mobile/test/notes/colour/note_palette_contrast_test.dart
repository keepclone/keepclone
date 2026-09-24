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

/// The icon on a control over a coloured note is `onSurface` on
/// `controlSurfaceOf`, and the step is as large as it may be while that
/// icon stays readable: the claim is checked over the app's own two
/// schemes, for every swatch a note can wear.
void main() {
  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark),
  ]) {
    final colours = theme.colorScheme;
    test('in $name, an icon on a control over every swatch clears 4.5:1', () {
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
}
