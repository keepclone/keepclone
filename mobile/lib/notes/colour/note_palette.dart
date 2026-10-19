import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';

/// What a note paints in one brightness: its own fill, and the fill of a
/// control over it.
typedef NotePaint = ({Color surface, Color control});

/// What a note's colour paints, from what the core answers.
///
/// **No colour is decided here.** The core reads the text a note stores
/// and hands every card and note its [NoteColour]: Keep's swatch, a
/// readable shade of an imported hex, or unreadable, each with its fills
/// in both brightnesses (`keepclone_core`'s `colour.rs`, ADR-0033). This
/// shell picks the brightness it is drawing and turns a number into a
/// `Color`; it parses no hex and holds no rule.
///
/// Text and icons on a painted note take the scheme's `onSurface`, which
/// the core holds readable on the fills it hands over (`NoteColour`'s
/// own doc says to what ratio).
abstract final class NotePalette {
  /// What a note of [colour] paints in [brightness], or null for
  /// Default and for a colour the core could not read, which paint
  /// nothing of their own.
  static NotePaint? paintOf(NoteColour? colour, Brightness brightness) {
    final (light, dark) = switch (colour) {
      NoteColour_Swatch(:final light, :final dark) ||
      NoteColour_Shade(:final light, :final dark) => (light, dark),
      NoteColour_Unreadable() || null => (null, null),
    };
    final fill = brightness == Brightness.light ? light : dark;
    if (fill == null) return null;
    return _paint(fill);
  }

  /// What [swatch] paints in [brightness]: the colour sheet's tile.
  static NotePaint swatchPaint(Swatch swatch, Brightness brightness) =>
      _paint(brightness == Brightness.light ? swatch.light : swatch.dark);

  static NotePaint _paint(Fill fill) =>
      (surface: colourOf(fill.surface), control: colourOf(fill.control));

  /// The opaque colour of a `0xRRGGBB` the core answers.
  static Color colourOf(int rgb) => Color(0xFF000000 | rgb);
}

/// Keep's eleven as the core answers them, carried on each `ThemeData`
/// so the colour sheet reads them where it reads every other colour.
///
/// Built once, beside the two schemes, from the core's `theme()`; both
/// brightnesses carry the same list, since each swatch holds both.
@immutable
class NotePaletteTheme extends ThemeExtension<NotePaletteTheme> {
  const NotePaletteTheme(this.swatches);

  /// Keep's eleven, in Keep's order. Default is not one of them.
  final List<Swatch> swatches;

  /// The palette of the theme [context] draws under. Every theme this
  /// app builds carries one; a theme without it is a wiring defect.
  static List<Swatch> of(BuildContext context) {
    final palette = Theme.of(context).extension<NotePaletteTheme>();
    if (palette == null) {
      throw StateError('the theme carries no NotePaletteTheme');
    }
    return palette.swatches;
  }

  @override
  NotePaletteTheme copyWith({List<Swatch>? swatches}) =>
      NotePaletteTheme(swatches ?? this.swatches);

  /// The palette does not tween: a swatch is a value a note stores, and
  /// halfway between two of them is neither.
  @override
  NotePaletteTheme lerp(NotePaletteTheme? other, double t) =>
      t < 0.5 || other == null ? this : other;
}
