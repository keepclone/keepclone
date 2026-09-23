import 'package:flutter/material.dart';

/// The app's light and dark, and the only place either is decided.
///
/// Both come from one amber seed, with the roles below named here rather
/// than left to the derivation, so that swapping one is one edit in one
/// place:
///
/// - [darkGround], the `surface` every screen, dialog and sheet is
///   painted on. The amber seed's own dark, which the old client
///   shipped; Keep's `#202124` was the alternative, and on it the
///   Default and Chalk notes melt into the ground.
/// - [darkHairline] and [lightHairline], the `outlineVariant` an
///   uncoloured note is outlined with in place of a shadow, in each
///   brightness. In dark `surfaceContainerLow` is a step from the ground
///   too small to see; in light it is the line, as in Keep, that sets
///   the card off. Each is the seed's own `outlineVariant`.
///
/// The note colours' own darks are `note_palette.dart`'s, not these.
abstract final class AppTheme {
  static const _seed = Colors.amber;

  static const darkGround = Color(0xFF17130B);

  static const darkHairline = Color(0xFF4D4639);

  static const lightHairline = Color(0xFFD0C5B4);

  static final light = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: _seed,
    ).copyWith(outlineVariant: lightHairline),
  );

  static final dark = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: Brightness.dark,
    ).copyWith(surface: darkGround, outlineVariant: darkHairline),
  );
}
