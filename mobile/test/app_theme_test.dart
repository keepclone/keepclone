import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/app_theme.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/colour/note_palette.dart';

import 'support/theme_fixture.dart';

/// Every role the core answers, with the scheme's getter for it.
final _roles =
    <String, (int Function(SchemeColours), Color Function(ColorScheme))>{
      'primary': ((answered) => answered.primary, (built) => built.primary),
      'onPrimary': (
        (answered) => answered.onPrimary,
        (built) => built.onPrimary,
      ),
      'primaryContainer': (
        (answered) => answered.primaryContainer,
        (built) => built.primaryContainer,
      ),
      'onPrimaryContainer': (
        (answered) => answered.onPrimaryContainer,
        (built) => built.onPrimaryContainer,
      ),
      'primaryFixed': (
        (answered) => answered.primaryFixed,
        (built) => built.primaryFixed,
      ),
      'primaryFixedDim': (
        (answered) => answered.primaryFixedDim,
        (built) => built.primaryFixedDim,
      ),
      'onPrimaryFixed': (
        (answered) => answered.onPrimaryFixed,
        (built) => built.onPrimaryFixed,
      ),
      'onPrimaryFixedVariant': (
        (answered) => answered.onPrimaryFixedVariant,
        (built) => built.onPrimaryFixedVariant,
      ),
      'secondary': (
        (answered) => answered.secondary,
        (built) => built.secondary,
      ),
      'onSecondary': (
        (answered) => answered.onSecondary,
        (built) => built.onSecondary,
      ),
      'secondaryContainer': (
        (answered) => answered.secondaryContainer,
        (built) => built.secondaryContainer,
      ),
      'onSecondaryContainer': (
        (answered) => answered.onSecondaryContainer,
        (built) => built.onSecondaryContainer,
      ),
      'secondaryFixed': (
        (answered) => answered.secondaryFixed,
        (built) => built.secondaryFixed,
      ),
      'secondaryFixedDim': (
        (answered) => answered.secondaryFixedDim,
        (built) => built.secondaryFixedDim,
      ),
      'onSecondaryFixed': (
        (answered) => answered.onSecondaryFixed,
        (built) => built.onSecondaryFixed,
      ),
      'onSecondaryFixedVariant': (
        (answered) => answered.onSecondaryFixedVariant,
        (built) => built.onSecondaryFixedVariant,
      ),
      'tertiary': ((answered) => answered.tertiary, (built) => built.tertiary),
      'onTertiary': (
        (answered) => answered.onTertiary,
        (built) => built.onTertiary,
      ),
      'tertiaryContainer': (
        (answered) => answered.tertiaryContainer,
        (built) => built.tertiaryContainer,
      ),
      'onTertiaryContainer': (
        (answered) => answered.onTertiaryContainer,
        (built) => built.onTertiaryContainer,
      ),
      'tertiaryFixed': (
        (answered) => answered.tertiaryFixed,
        (built) => built.tertiaryFixed,
      ),
      'tertiaryFixedDim': (
        (answered) => answered.tertiaryFixedDim,
        (built) => built.tertiaryFixedDim,
      ),
      'onTertiaryFixed': (
        (answered) => answered.onTertiaryFixed,
        (built) => built.onTertiaryFixed,
      ),
      'onTertiaryFixedVariant': (
        (answered) => answered.onTertiaryFixedVariant,
        (built) => built.onTertiaryFixedVariant,
      ),
      'error': ((answered) => answered.error, (built) => built.error),
      'onError': ((answered) => answered.onError, (built) => built.onError),
      'errorContainer': (
        (answered) => answered.errorContainer,
        (built) => built.errorContainer,
      ),
      'onErrorContainer': (
        (answered) => answered.onErrorContainer,
        (built) => built.onErrorContainer,
      ),
      'surface': ((answered) => answered.surface, (built) => built.surface),
      'onSurface': (
        (answered) => answered.onSurface,
        (built) => built.onSurface,
      ),
      'surfaceDim': (
        (answered) => answered.surfaceDim,
        (built) => built.surfaceDim,
      ),
      'surfaceBright': (
        (answered) => answered.surfaceBright,
        (built) => built.surfaceBright,
      ),
      'surfaceContainerLowest': (
        (answered) => answered.surfaceContainerLowest,
        (built) => built.surfaceContainerLowest,
      ),
      'surfaceContainerLow': (
        (answered) => answered.surfaceContainerLow,
        (built) => built.surfaceContainerLow,
      ),
      'surfaceContainer': (
        (answered) => answered.surfaceContainer,
        (built) => built.surfaceContainer,
      ),
      'surfaceContainerHigh': (
        (answered) => answered.surfaceContainerHigh,
        (built) => built.surfaceContainerHigh,
      ),
      'surfaceContainerHighest': (
        (answered) => answered.surfaceContainerHighest,
        (built) => built.surfaceContainerHighest,
      ),
      'onSurfaceVariant': (
        (answered) => answered.onSurfaceVariant,
        (built) => built.onSurfaceVariant,
      ),
      'outline': ((answered) => answered.outline, (built) => built.outline),
      'outlineVariant': (
        (answered) => answered.outlineVariant,
        (built) => built.outlineVariant,
      ),
      'shadow': ((answered) => answered.shadow, (built) => built.shadow),
      'scrim': ((answered) => answered.scrim, (built) => built.scrim),
      'inverseSurface': (
        (answered) => answered.inverseSurface,
        (built) => built.inverseSurface,
      ),
      'onInverseSurface': (
        (answered) => answered.onInverseSurface,
        (built) => built.onInverseSurface,
      ),
      'inversePrimary': (
        (answered) => answered.inversePrimary,
        (built) => built.inversePrimary,
      ),
      'surfaceTint': (
        (answered) => answered.surfaceTint,
        (built) => built.surfaceTint,
      ),
    };

/// The app's two themes are the core's colours, role for role, and each
/// carries the core's palette for the colour sheet.
void main() {
  final colours = ThemeFixture.colours;

  for (final (brightness, theme, scheme) in [
    (Brightness.light, AppTheme.light(colours), colours.light),
    (Brightness.dark, AppTheme.dark(colours), colours.dark),
  ]) {
    final name = brightness.name;

    test('the $name scheme holds every role the core answers', () {
      final misses = [
        for (final MapEntry(key: role, value: (core, built)) in _roles.entries)
          if (built(theme.colorScheme) != NotePalette.colourOf(core(scheme)))
            role,
      ];

      check(theme.colorScheme.brightness).equals(brightness);
      check(misses).isEmpty();
    });

    test('the $name theme carries the core palette for the sheet', () {
      final palette = theme.extension<NotePaletteTheme>();

      check(palette?.swatches).isNotNull().deepEquals(colours.palette);
    });
  }
}
