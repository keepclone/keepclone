import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/core/theme/note_palette.dart';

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

  group('a coloured note is one the text still reads on', () {
    // The palette is Keep's, and this scheme is not: nothing guarantees the
    // two agree until it is checked. `onSurface` is what a note's title, its
    // body and its editor's controls are all drawn in, so it is the one pair
    // that decides whether a swatch is usable at all.
    for (final theme in {
      'light': AppTheme.light(),
      'dark': AppTheme.dark(),
    }.entries) {
      final colours = theme.value.colorScheme;

      for (final swatch in NotePalette.swatches) {
        test('${swatch.name} reads at 4.5:1 in ${theme.key}', () {
          final surface = NotePalette.surfaceOf(
            swatch.value,
            colours.brightness,
          );

          check(
            contrast(colours.onSurface, surface ?? colours.surface),
          ).isGreaterOrEqual(4.5);
        });

        test('and so does a bar over ${swatch.name} in ${theme.key}', () {
          // The strip and the app bar paint this, and an off style toggle
          // and a disabled action sit on it with no fill of their own. It is
          // what bounds the step `NotePalette.barSurfaceOf` may take.
          final surface =
              NotePalette.surfaceOf(swatch.value, colours.brightness) ??
              colours.surface;

          final bar = NotePalette.barSurfaceOf(surface, colours);

          check(contrast(colours.onSurface, bar)).isGreaterOrEqual(4.5);
        });
      }
    }

    test('and so is any colour an importer sends, at every hue', () {
      // The derivation exists for a palette this app has never heard of, so
      // what it has to hold for is every hue rather than the eleven: the
      // worst case is a fully saturated one, and it is not in the table.
      final colours = AppTheme.dark().colorScheme;

      for (var hue = 0.0; hue < 360; hue += 5) {
        final source = HSLColor.fromAHSL(1, hue, 1, 0.5).toColor();
        final hex = NotePalette.hexOf(source);

        final derived = NotePalette.surfaceOf(hex, Brightness.dark);

        check(
          contrast(colours.onSurface, derived ?? colours.surface),
          because: 'a note imported at hue $hue',
        ).isGreaterOrEqual(4.5);
      }
    });
  });

  test('a bar over a coloured note is a step off it, of the usual size', () {
    // The same statement the uncoloured editor makes, moved onto the note's
    // own colour: the bar has to be visible over the note, and it must not
    // become a band -- so it is measured against the step the screen already
    // spends between `surface` and `barSurface`.
    double step(Color from, Color to) => contrast(from, to) - 1;

    for (final theme in {
      'light': AppTheme.light(),
      'dark': AppTheme.dark(),
    }.entries) {
      final colours = theme.value.colorScheme;
      final plain = step(colours.surface, AppTheme.barSurface(colours));

      for (final swatch in NotePalette.swatches) {
        final surface =
            NotePalette.surfaceOf(swatch.value, colours.brightness) ??
            colours.surface;

        final taken = step(surface, NotePalette.barSurfaceOf(surface, colours));

        check(
          taken,
          because: '${swatch.name} in ${theme.key} has to show a bar over it',
        ).isGreaterThan(0);
        check(
            taken / plain,
            because: '${swatch.name} in ${theme.key} takes the usual step',
          )
          ..isGreaterOrEqual(0.4)
          ..isLessOrEqual(2);
      }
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
