import 'package:flutter/material.dart';

/// Centralized Material 3 theme, seeded from a single color per
/// CLAUDE.md's `ColorScheme.fromSeed` guidance.
abstract final class AppTheme {
  static const _seedColor = Colors.amber;

  static ThemeData light() => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: Brightness.light,
    ),
  );

  static ThemeData dark() => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: Brightness.dark,
    ),
  );
}
