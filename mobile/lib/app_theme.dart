import 'package:flutter/material.dart';

import 'core/core_bindings.dart';
import 'notes/colour/note_palette.dart';

/// The app's light and dark `ThemeData`, built from the colours the core
/// answers (`theme()`), role for role.
///
/// **No colour is decided here.** The values, and why the ground and
/// the hairlines are the ones they are, are the core's (`colour.rs` in
/// `keepclone-core`), the same for every shell; this file is Flutter's
/// tooling over them. Each `ThemeData` also carries the note palette,
/// which the colour sheet reads ([NotePaletteTheme]).
///
/// Built once, before `runApp`: the root rebuilds `MaterialApp` on every
/// theme-mode change, and a theme built in `build()` would be rebuilt
/// with it.
abstract final class AppTheme {
  /// The light theme from [colours].
  static ThemeData light(ThemeColours colours) =>
      _theme(colours.light, Brightness.light, colours.palette);

  /// The dark theme from [colours].
  static ThemeData dark(ThemeColours colours) =>
      _theme(colours.dark, Brightness.dark, colours.palette);

  static ThemeData _theme(
    SchemeColours scheme,
    Brightness brightness,
    List<Swatch> palette,
  ) => ThemeData(
    colorScheme: _scheme(scheme, brightness),
    extensions: [NotePaletteTheme(palette)],
  );

  /// Every role the core answers, and nothing else. The three roles
  /// Flutter has deprecated are left out and read `surface`,
  /// `onSurface` and `surface` through their getters.
  static ColorScheme _scheme(SchemeColours roles, Brightness brightness) {
    Color colour(int rgb) => NotePalette.colourOf(rgb);
    return ColorScheme(
      brightness: brightness,
      primary: colour(roles.primary),
      onPrimary: colour(roles.onPrimary),
      primaryContainer: colour(roles.primaryContainer),
      onPrimaryContainer: colour(roles.onPrimaryContainer),
      primaryFixed: colour(roles.primaryFixed),
      primaryFixedDim: colour(roles.primaryFixedDim),
      onPrimaryFixed: colour(roles.onPrimaryFixed),
      onPrimaryFixedVariant: colour(roles.onPrimaryFixedVariant),
      secondary: colour(roles.secondary),
      onSecondary: colour(roles.onSecondary),
      secondaryContainer: colour(roles.secondaryContainer),
      onSecondaryContainer: colour(roles.onSecondaryContainer),
      secondaryFixed: colour(roles.secondaryFixed),
      secondaryFixedDim: colour(roles.secondaryFixedDim),
      onSecondaryFixed: colour(roles.onSecondaryFixed),
      onSecondaryFixedVariant: colour(roles.onSecondaryFixedVariant),
      tertiary: colour(roles.tertiary),
      onTertiary: colour(roles.onTertiary),
      tertiaryContainer: colour(roles.tertiaryContainer),
      onTertiaryContainer: colour(roles.onTertiaryContainer),
      tertiaryFixed: colour(roles.tertiaryFixed),
      tertiaryFixedDim: colour(roles.tertiaryFixedDim),
      onTertiaryFixed: colour(roles.onTertiaryFixed),
      onTertiaryFixedVariant: colour(roles.onTertiaryFixedVariant),
      error: colour(roles.error),
      onError: colour(roles.onError),
      errorContainer: colour(roles.errorContainer),
      onErrorContainer: colour(roles.onErrorContainer),
      surface: colour(roles.surface),
      onSurface: colour(roles.onSurface),
      surfaceDim: colour(roles.surfaceDim),
      surfaceBright: colour(roles.surfaceBright),
      surfaceContainerLowest: colour(roles.surfaceContainerLowest),
      surfaceContainerLow: colour(roles.surfaceContainerLow),
      surfaceContainer: colour(roles.surfaceContainer),
      surfaceContainerHigh: colour(roles.surfaceContainerHigh),
      surfaceContainerHighest: colour(roles.surfaceContainerHighest),
      onSurfaceVariant: colour(roles.onSurfaceVariant),
      outline: colour(roles.outline),
      outlineVariant: colour(roles.outlineVariant),
      shadow: colour(roles.shadow),
      scrim: colour(roles.scrim),
      inverseSurface: colour(roles.inverseSurface),
      onInverseSurface: colour(roles.onInverseSurface),
      inversePrimary: colour(roles.inversePrimary),
      surfaceTint: colour(roles.surfaceTint),
    );
  }
}
