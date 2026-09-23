import 'package:flutter/material.dart';

/// The app's light and dark, and the only place either is decided.
///
/// Both come from one amber seed. The dark one is the seed's own dark
/// with two roles named here rather than left to the derivation, so
/// that swapping the ground is one edit in one place:
///
/// - [darkGround], the `surface` every screen, dialog and sheet is
///   painted on. The amber seed's own dark, which the old client
///   shipped; Keep's `#202124` was the alternative, and on it the
///   Default and Chalk notes melt into the ground.
/// - [darkHairline], the `outlineVariant` an uncoloured note is
///   outlined with in dark, where `surfaceContainerLow` is a step from
///   the ground too small to see. The seed's own `outlineVariant`.
///
/// The note colours' own darks are `note_palette.dart`'s, not these.
abstract final class AppTheme {
  static const _seed = Colors.amber;

  static const darkGround = Color(0xFF17130B);

  static const darkHairline = Color(0xFF4D4639);

  static final light = ThemeData(
    colorScheme: ColorScheme.fromSeed(seedColor: _seed),
  );

  static final dark = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: Brightness.dark,
    ).copyWith(surface: darkGround, outlineVariant: darkHairline),
  );
}
