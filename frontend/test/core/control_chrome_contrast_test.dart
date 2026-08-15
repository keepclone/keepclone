import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';

/// The editor's control chrome, held to `frontend/CLAUDE.md`'s 4.5:1.
///
/// No widgets: every pair here is a decision made in `app_theme.dart`, and
/// what is being checked is the decision, not its rendering. The two schemes
/// are derived from one seed, so a pair that clears the bar in light can miss
/// it in dark and nothing on screen would say so — this is the only place
/// that would notice.
///
/// It is also what would have caught `outline`, which reads as a plausible
/// role for a disabled icon and lands near 4.1:1 on `surfaceContainerLow` in
/// the light scheme (`10-description.md`, Decision).
void main() {
  /// The WCAG 2.x contrast ratio between [foreground] and [background].
  ///
  /// Both colours must be opaque, which every scheme role is: the formula
  /// takes relative luminance and knows nothing about what is behind a
  /// translucent colour.
  double contrast(Color foreground, Color background) {
    final first = foreground.computeLuminance();
    final second = background.computeLuminance();
    final lighter = first > second ? first : second;
    final darker = first > second ? second : first;
    return (lighter + 0.05) / (darker + 0.05);
  }

  /// The pairs `app_theme.dart` resolves, named the way the tables in
  /// `10-description.md` name them.
  ///
  /// Two of these paint no fill at all — a disabled action and an off style
  /// toggle — so what their icons actually sit on is the strip behind them,
  /// not a colour the button chose. The strip is two colours depending on
  /// where the note is scrolled, so both are here: an icon that clears the
  /// bar on a bare strip and misses it on a painted one is still unreadable
  /// half the time.
  Map<String, (Color, Color)> pairsOf(ColorScheme colours) => {
    'an enabled action': (colours.onSurface, colours.surfaceContainerHighest),
    'a disabled action on a bare strip': (
      colours.onSurfaceVariant,
      colours.surface,
    ),
    'a disabled action on a painted strip': (
      colours.onSurfaceVariant,
      AppTheme.barSurface(colours),
    ),
    'a style toggle that is on': (
      colours.onSecondaryContainer,
      colours.secondaryContainer,
    ),
    'a style toggle that is off on a bare strip': (
      colours.onSurface,
      colours.surface,
    ),
    'a style toggle that is off on a painted strip': (
      colours.onSurface,
      AppTheme.barSurface(colours),
    ),
  };

  for (final theme in {
    'light': AppTheme.light(),
    'dark': AppTheme.dark(),
  }.entries) {
    group('in ${theme.key}', () {
      final pairs = pairsOf(theme.value.colorScheme);

      for (final pair in pairs.entries) {
        test('${pair.key} reads at 4.5:1 or better', () {
          final (foreground, background) = pair.value;

          final ratio = contrast(foreground, background);

          check(ratio, because: '${pair.key} in ${theme.key}') //
              .isGreaterOrEqual(4.5);
        });
      }
    });
  }

  test('a disabled action is told from a live one by its fill as well', () {
    // Half of the disabled signal: the icon steps down a role, and the fill
    // goes altogether so the control stops looking pressable. Leaving the
    // fill would put the whole signal on the icon, which is what Material's
    // 38% alpha does and what this chrome replaces.
    for (final colours in [
      AppTheme.light().colorScheme,
      AppTheme.dark().colorScheme,
    ]) {
      check(colours.surfaceContainerHighest.a).isGreaterThan(0);
      check(colours.onSurfaceVariant).not((c) {
        c.equals(colours.onSurface);
      });
    }
  });

  test('a bar is told from the note under it and from the controls on it', () {
    // The ladder this screen is built on, in one place. `surfaceContainerLow`
    // is the token a bar over content ought to take and cannot: on this
    // amber seed it lands three values off `surface`, and a band nobody can
    // see is a band that says nothing (`app_theme.dart`, `barSurface`).
    double step(Color from, Color to) =>
        (from.computeLuminance() - to.computeLuminance()).abs();

    for (final theme in {
      'light': AppTheme.light(),
      'dark': AppTheme.dark(),
    }.entries) {
      final colours = theme.value.colorScheme;
      final bar = AppTheme.barSurface(colours);

      check(
        step(colours.surface, bar),
        because: 'the bar has to be visible over the note in ${theme.key}',
      ).isGreaterThan(step(colours.surface, colours.surfaceContainerLow));
      check(
        step(bar, colours.surfaceContainerHighest),
        because: 'a control has to stay legible on a bar in ${theme.key}',
      ).isGreaterThan(0);
    }
  });
}
