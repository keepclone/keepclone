import 'package:flutter/material.dart';

/// One of the eleven colours a note can be given, and how it renders in each
/// brightness.
///
/// **Both values live on one record, deliberately.** Eleven lights in one
/// list and eleven darks in another is the drift this table is most likely
/// to die of: reorder one of them and a swatch renders another swatch's
/// dark, which nothing would report.
///
/// [value] is derived from [light] rather than stored beside it, for the
/// same reason: what is written to the record and what is painted in light
/// mode are one number, so they cannot disagree.
@immutable
class NoteSwatch {
  const NoteSwatch({
    required this.name,
    required this.light,
    required this.dark,
  });

  /// What this colour is called, which is what a screen reader says.
  final String name;

  /// Keep's own light value, and the one this app stores.
  final Color light;

  /// Keep's own dark value. Not derivable from [light]: Keep shifts hue as
  /// well as lightness -- Sand goes from a yellow at 54 degrees to a brown
  /// at 35 -- which is the whole reason there is a table rather than a
  /// formula.
  final Color dark;

  /// What a note carrying this swatch stores, as `#RRGGBB`.
  String get value => NotePalette.hexOf(light);
}

/// The colours a note can be given, and what they paint.
///
/// **A note stores one hex, always the light value.** It is the colour's
/// identity rather than its rendering, so the same record reads as Keep's
/// light coral on one device and Keep's dark coral on another
/// (`doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md`).
///
/// Here rather than in the notes slice because
/// `frontend/CLAUDE.md` says `core/theme/` is where colours are decided and
/// the only place they are; beside `app_theme.dart` rather than inside it
/// because a palette is a second subject.
abstract final class NotePalette {
  /// Keep's eleven, at Keep's own values.
  ///
  /// The order is Keep's own, which is what makes an imported note land on
  /// the swatch its user expects to see selected. Default is not here: it is
  /// the absence of a colour, stored as null, and the sheet offers it as a
  /// tile of its own.
  static const swatches = <NoteSwatch>[
    NoteSwatch(
      name: 'Coral',
      light: Color(0xFFFAAFA8),
      dark: Color(0xFF77172E),
    ),
    NoteSwatch(
      name: 'Peach',
      light: Color(0xFFF39F76),
      dark: Color(0xFF692B17),
    ),
    NoteSwatch(name: 'Sand', light: Color(0xFFFFF8B8), dark: Color(0xFF7C4A03)),
    NoteSwatch(name: 'Mint', light: Color(0xFFE2F6D3), dark: Color(0xFF264D3B)),
    NoteSwatch(name: 'Sage', light: Color(0xFFB4DDD3), dark: Color(0xFF0C625D)),
    NoteSwatch(name: 'Fog', light: Color(0xFFD4E4ED), dark: Color(0xFF256377)),
    NoteSwatch(
      name: 'Storm',
      light: Color(0xFFAECCDC),
      dark: Color(0xFF284255),
    ),
    NoteSwatch(name: 'Dusk', light: Color(0xFFD3BFDB), dark: Color(0xFF472E5B)),
    NoteSwatch(
      name: 'Blossom',
      light: Color(0xFFF6E2DD),
      dark: Color(0xFF6C394F),
    ),
    NoteSwatch(name: 'Clay', light: Color(0xFFE9E3D4), dark: Color(0xFF4B443A)),
    NoteSwatch(
      name: 'Chalk',
      light: Color(0xFFEFEFF1),
      dark: Color(0xFF232427),
    ),
  ];

  /// The surface a note of [colour] paints in [brightness], or null when it
  /// has none.
  ///
  /// Four steps, and the order is the whole rule:
  ///
  /// 1. null is Default, and paints nothing of its own.
  /// 2. A value this app ships takes its light or its dark from the table.
  ///    Matched case-insensitively, so a writer that emitted lower case
  ///    still gets Keep's dark rather than a derived one.
  /// 3. Any other `#RRGGBB` paints verbatim in light and [_derivedDark] in
  ///    dark. That is what lets an importer write a colour from a palette
  ///    this app has never heard of.
  /// 4. Anything else paints nothing. **It does not throw and it does not
  ///    quarantine**: colour is decoration, and holding the record would
  ///    cost the user their text over it. The value is stored and re-emitted
  ///    verbatim either way, so a device that does understand it keeps it.
  static Color? surfaceOf(String? colour, Brightness brightness) {
    if (colour == null) return null;
    final light = brightness == Brightness.light;
    final swatch = _byValue[colour.toUpperCase()];
    if (swatch != null) return light ? swatch.light : swatch.dark;
    final parsed = parse(colour);
    if (parsed == null) return null;
    return light ? parsed : _derivedDark(parsed);
  }

  /// The fill a control on a note of [noteColour] wears, the way
  /// `surfaceContainerHighest` is a step over `surface`.
  ///
  /// One expression for both brightnesses, and it is correct in both for a
  /// reason worth writing down: `onSurface` is dark in the light scheme and
  /// light in the dark one, so blending toward it darkens the step in light
  /// and lifts it in dark -- which is the direction Material states
  /// elevation in each.
  ///
  /// **The alpha is a ceiling, not a taste.** The icon on that control is
  /// `onSurface` over it, and 0.07 is the largest step that keeps every one
  /// of the eleven clear of 4.5:1 in dark -- Fog is the binding one, at
  /// 4.54:1, and 0.08 drops it to 4.46. What it buys is a step of the same
  /// order as the uncoloured `surface` to [AppTheme.barSurface] one:
  /// 1.13--1.15 against 1.16 in light, 1.14--1.20 against 1.28 in dark.
  /// `control_chrome_contrast_test.dart` holds both halves.
  ///
  /// **It is a ceiling the whole screen shares, which is why the bars gave
  /// it up.** There is room over a coloured note for exactly one rung -- at
  /// 0.035 the step vanishes, at 0.08 the icon does -- so a bar that spent
  /// it and a control that spent it again could not both be read. The bars
  /// wear the note flat and the rung is the control's (`B025`).
  static Color controlSurfaceOf(Color noteColour, ColorScheme colours) =>
      Color.alphaBlend(
        colours.onSurface.withValues(alpha: _controlStep),
        noteColour,
      );

  /// [colour] as the `#RRGGBB` a record stores, in upper case.
  static String hexOf(Color colour) {
    final rgb = colour.toARGB32() & 0xFFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  /// The colour [hex] denotes, or null when it is not `#RRGGBB`.
  ///
  /// The one place a stored value is read. Nothing normalises it on the way
  /// in, which is what makes "a value this build cannot read survives a read
  /// and a re-push unchanged" fall out rather than be built.
  static Color? parse(String hex) {
    if (!_hexShape.hasMatch(hex)) return null;
    return Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
  }

  /// What a hex outside the table paints in dark: its own hue and
  /// saturation, at a lightness dark mode can carry.
  ///
  /// It does not reproduce Keep's darks -- the table is what does that --
  /// and it does not have to. What it has to be is *readable*, and setting
  /// the lightness rather than scaling it is what makes that true whatever
  /// arrives: a source that is already dark lands in the same band as a
  /// pastel one.
  ///
  /// **0.20 is the largest lightness that clears 4.5:1 for every hue.**
  /// `onSurface` over a fully saturated colour in the dark scheme reaches
  /// 4.69:1 at 0.20 and 4.49:1 at 0.205, and the worst hue is 60 -- pure
  /// yellow, which is exactly what an importer is most likely to send.
  /// Keep's own eleven darks sit between 0.15 and 0.32, so this is inside
  /// the band they occupy rather than beside it.
  static Color _derivedDark(Color colour) =>
      HSLColor.fromColor(colour).withLightness(_darkLightness).toColor();

  static const _darkLightness = 0.20;

  static const _controlStep = 0.07;

  static final _hexShape = RegExp(r'^#[0-9A-Fa-f]{6}$');

  /// The table, keyed by what a record stores. Built once: [swatches] is
  /// const and this is derived from it, so there is no second list to
  /// disagree with.
  static final _byValue = {for (final swatch in swatches) swatch.value: swatch};
}
