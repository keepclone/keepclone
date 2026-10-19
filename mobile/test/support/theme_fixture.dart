import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:keepclone/app_theme.dart';
import 'package:keepclone/core/core_bindings.dart';

/// The app's colours as the core answers them, and the two themes the
/// app builds from them.
///
/// Read from `core/crates/keepclone-core/fixtures/theme.json`, which the
/// core's own test holds equal to `theme()`: so a widget test draws the
/// app's real colours, and a colour moved in the core fails in Rust
/// rather than leaving these tests on the old values, as the golden-path
/// walks do for replies ([GoldenPath]).
abstract final class ThemeFixture {
  /// From `mobile/`, which is where `fvm flutter test` starts.
  static const path = '../core/crates/keepclone-core/fixtures/theme.json';

  static final ThemeColours colours = _read();

  static final ThemeData light = AppTheme.light(colours);

  static final ThemeData dark = AppTheme.dark(colours);

  /// The app's theme in [brightness].
  static ThemeData of(Brightness brightness) =>
      brightness == Brightness.light ? light : dark;

  /// The swatch called [name] as a card or a note carries it.
  static NoteColour swatch(String name) {
    final index = colours.palette.indexWhere((swatch) => swatch.name == name);
    if (index < 0) throw StateError('no swatch $name in $path');
    final swatch = colours.palette[index];
    return NoteColour.swatch(
      index: index,
      light: swatch.light,
      dark: swatch.dark,
    );
  }

  /// What a fake core answers for a note storing [value]: Default for
  /// null, and the swatch whose value it is. Only the palette's own
  /// values are known here, as written; any other text is the core's
  /// rule to read, and a test that needs one builds its [NoteColour].
  static NoteColour? stored(String? value) {
    if (value == null) return null;
    final swatch = colours.palette.where((swatch) => swatch.value == value);
    if (swatch.isEmpty) throw StateError('$value is no swatch in $path');
    return ThemeFixture.swatch(swatch.single.name);
  }

  static ThemeColours _read() {
    final file = File(path);
    if (!file.existsSync()) throw StateError('no theme at $path');
    final it = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    return ThemeColours(
      light: _scheme(it['light']! as Map<String, Object?>),
      dark: _scheme(it['dark']! as Map<String, Object?>),
      palette: [
        for (final swatch in it['palette']! as List<Object?>)
          _swatch(swatch! as Map<String, Object?>),
      ],
    );
  }
}

/// A note's colour as the core's JSON carries it: null for Default, and
/// otherwise tagged by `type`.
NoteColour? noteColourFrom(Object? json) {
  if (json == null) return null;
  final it = json as Map<String, Object?>;
  return switch (it['type']) {
    'swatch' => NoteColour.swatch(
      index: it['index']! as int,
      light: fillFrom(it['light']),
      dark: fillFrom(it['dark']),
    ),
    'shade' => NoteColour.shade(
      light: fillFrom(it['light']),
      dark: fillFrom(it['dark']),
    ),
    'unreadable' => const NoteColour.unreadable(),
    final other => throw FormatException('a note colour of type $other'),
  };
}

Fill fillFrom(Object? json) {
  final it = json! as Map<String, Object?>;
  return Fill(surface: it['surface']! as int, control: it['control']! as int);
}

Swatch _swatch(Map<String, Object?> it) => Swatch(
  name: it['name']! as String,
  value: it['value']! as String,
  light: fillFrom(it['light']),
  dark: fillFrom(it['dark']),
);

SchemeColours _scheme(Map<String, Object?> it) {
  int role(String name) => it[name]! as int;
  return SchemeColours(
    primary: role('primary'),
    onPrimary: role('onPrimary'),
    primaryContainer: role('primaryContainer'),
    onPrimaryContainer: role('onPrimaryContainer'),
    primaryFixed: role('primaryFixed'),
    primaryFixedDim: role('primaryFixedDim'),
    onPrimaryFixed: role('onPrimaryFixed'),
    onPrimaryFixedVariant: role('onPrimaryFixedVariant'),
    secondary: role('secondary'),
    onSecondary: role('onSecondary'),
    secondaryContainer: role('secondaryContainer'),
    onSecondaryContainer: role('onSecondaryContainer'),
    secondaryFixed: role('secondaryFixed'),
    secondaryFixedDim: role('secondaryFixedDim'),
    onSecondaryFixed: role('onSecondaryFixed'),
    onSecondaryFixedVariant: role('onSecondaryFixedVariant'),
    tertiary: role('tertiary'),
    onTertiary: role('onTertiary'),
    tertiaryContainer: role('tertiaryContainer'),
    onTertiaryContainer: role('onTertiaryContainer'),
    tertiaryFixed: role('tertiaryFixed'),
    tertiaryFixedDim: role('tertiaryFixedDim'),
    onTertiaryFixed: role('onTertiaryFixed'),
    onTertiaryFixedVariant: role('onTertiaryFixedVariant'),
    error: role('error'),
    onError: role('onError'),
    errorContainer: role('errorContainer'),
    onErrorContainer: role('onErrorContainer'),
    surface: role('surface'),
    onSurface: role('onSurface'),
    surfaceDim: role('surfaceDim'),
    surfaceBright: role('surfaceBright'),
    surfaceContainerLowest: role('surfaceContainerLowest'),
    surfaceContainerLow: role('surfaceContainerLow'),
    surfaceContainer: role('surfaceContainer'),
    surfaceContainerHigh: role('surfaceContainerHigh'),
    surfaceContainerHighest: role('surfaceContainerHighest'),
    onSurfaceVariant: role('onSurfaceVariant'),
    outline: role('outline'),
    outlineVariant: role('outlineVariant'),
    shadow: role('shadow'),
    scrim: role('scrim'),
    inverseSurface: role('inverseSurface'),
    onInverseSurface: role('onInverseSurface'),
    inversePrimary: role('inversePrimary'),
    surfaceTint: role('surfaceTint'),
  );
}
