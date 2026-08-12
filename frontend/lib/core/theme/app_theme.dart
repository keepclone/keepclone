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
    extensions: const [StatusColors.light],
  );

  static ThemeData dark() => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: Brightness.dark,
    ),
    extensions: const [StatusColors.dark],
  );
}

/// The colours that carry meaning rather than style.
///
/// A warning cannot be drawn from the scheme here. The seed colour of this
/// app *is* amber, so `tertiary` and its neighbours are all in that family
/// and a warning taken from one would read as decoration — it would be the
/// same hue as an ordinary chip. So the one warning token is explicit, per
/// brightness, and chosen for contrast against the surface it sits on.
///
/// There is no `error` here: `colorScheme.error` already is one, and it is
/// the one thing in the scheme the seed does not swallow.
@immutable
class StatusColors extends ThemeExtension<StatusColors> {
  const StatusColors({required this.warning});

  /// Something needs attention but nothing is lost and nothing is stuck for
  /// the account as a whole.
  final Color warning;

  static const StatusColors light = StatusColors(warning: Color(0xFFB25E00));

  static const StatusColors dark = StatusColors(warning: Color(0xFFFFB77C));

  /// The tokens for [context], falling back to the light set.
  ///
  /// The fallback is for a widget test that builds a bare `MaterialApp`
  /// without this app's theme; the app itself always registers one.
  static StatusColors of(BuildContext context) =>
      Theme.of(context).extension<StatusColors>() ?? light;

  @override
  StatusColors copyWith({Color? warning}) =>
      StatusColors(warning: warning ?? this.warning);

  @override
  StatusColors lerp(ThemeExtension<StatusColors>? other, double t) {
    if (other is! StatusColors) return this;
    return StatusColors(warning: Color.lerp(warning, other.warning, t)!);
  }
}
