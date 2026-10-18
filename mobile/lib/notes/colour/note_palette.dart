import 'package:flutter/material.dart';

/// One of the eleven colours a note can be given, and how it renders in
/// each brightness.
///
/// **Both values live on one record, deliberately.** Eleven lights in
/// one list and eleven darks in another is the drift this table is most
/// likely to die of: reorder one of them and a swatch renders another
/// swatch's dark, which nothing would report.
///
/// [value] is derived from [light] rather than stored beside it, for the
/// same reason: what is written to the record and what is painted in
/// light mode are one number, so they cannot disagree.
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

  /// Keep's own dark value. Not derivable from [light]: Keep shifts hue
  /// as well as lightness — Sand goes from a yellow at 54 degrees to a
  /// brown at 35 — which is the whole reason there is a table rather
  /// than a formula.
  final Color dark;

  /// What a note carrying this swatch stores, as `#RRGGBB`.
  String get value => NotePalette.hexOf(light);
}

/// The colours a note can be given, and what they paint.
///
/// **A note stores one hex, always the light value.** It is the
/// colour's identity rather than its rendering, so the same record reads
/// as Keep's light coral on one device and Keep's dark coral on another
/// (ADR-0033). The core hands the value back verbatim and this shell
/// never normalises it: a colour from outside the eleven may paint a
/// shade of itself that reads, in either brightness, but the record
/// keeps what was sent.
///
/// One file, because `mobile/CLAUDE.md` says colours that grow past the
/// entry point get a file of their own and that file is the only place
/// they are decided.
abstract final class NotePalette {
  /// Keep's eleven, at Keep's own values.
  ///
  /// The order is Keep's own, which is what makes an imported note land
  /// on the swatch its user expects to see selected. Default is not
  /// here: it is the absence of a colour, stored as null.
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

  /// The surface a note of [colour] paints under [colours], or null when
  /// it has none.
  ///
  /// [colours] is the app's scheme in the brightness being drawn: its
  /// brightness picks the light or the dark, and its `onSurface` is the
  /// ink a colour from outside the table has to stay readable under.
  ///
  /// Four steps, and the order is the whole rule:
  ///
  /// 1. null is Default, and paints nothing of its own.
  /// 2. A value this app ships takes its light or its dark from the
  ///    table. Matched case-insensitively, so a writer that emitted
  ///    lower case still gets Keep's dark rather than a derived one.
  /// 3. Any other `#RRGGBB` paints [_readable]: its own hue and
  ///    saturation, moved in lightness only as far as the text and the
  ///    controls on it need to read. That is what lets an importer write
  ///    a colour from a palette this app has never heard of.
  /// 4. Anything else paints nothing. **It does not throw and it does
  ///    not quarantine**: colour is decoration, and holding the record
  ///    would cost the user their text over it.
  static Color? surfaceOf(String? colour, ColorScheme colours) {
    if (colour == null) return null;
    final light = colours.brightness == Brightness.light;
    final swatch = _byValue[colour.toUpperCase()];
    if (swatch != null) return light ? swatch.light : swatch.dark;
    final parsed = parse(colour);
    if (parsed == null) return null;
    return _readable(parsed, colours);
  }

  /// The fill a control on a note of [noteColour] wears, the way
  /// `surfaceContainerHighest` is a step over `surface`.
  ///
  /// One expression for both brightnesses, and it is correct in both for
  /// a reason worth writing down: `onSurface` is dark in the light
  /// scheme and light in the dark one, so blending toward it darkens the
  /// step in light and lifts it in dark — which is the direction
  /// Material states elevation in each.
  ///
  /// **The alpha is a ceiling, not a taste.** The icon on that control
  /// is `onSurface` over it, and 0.07 is the largest step that keeps
  /// every one of the eleven clear of 4.5:1 in dark — Fog is the binding
  /// one, at 4.54:1, and 0.08 drops it to 4.46. There is room over a
  /// coloured note for exactly one rung: at 0.035 the step vanishes, at
  /// 0.08 the icon does. A bar over a coloured note therefore wears the
  /// note flat and the rung belongs to the control.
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
  /// The one place a stored value is read. Nothing normalises it on the
  /// way in, which is what makes "a value this build cannot read
  /// survives a read and a re-push unchanged" fall out rather than be
  /// built.
  static Color? parse(String hex) {
    if (!_hexShape.hasMatch(hex)) return null;
    return Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
  }

  /// What a hex outside the table paints under [colours]: its own hue
  /// and saturation, at the lightness closest to where it starts at
  /// which `onSurface` on [controlSurfaceOf] it clears 4.5:1 (ADR-0033).
  ///
  /// **The control, not the text, is the bound.** A control's fill is
  /// the note's stepped toward `onSurface`, so it always sits closer to
  /// the ink than the note does: when the control reads, the text on the
  /// note reads too, and a lightness sized for the text alone leaves the
  /// buttons short of 4.5:1.
  ///
  /// In light it starts at the colour as sent, so one that already
  /// reads paints exactly as sent: the [Color] it was sent as, not one
  /// rebuilt from its hue, saturation and lightness. In dark it
  /// starts at [_darkStart], so a source that is already dark lands in
  /// the same band as a pastel one. From the start the lightness moves
  /// up in light and down in dark, away from the ink; at 1 or 0 every
  /// colour reads, so there is always an answer. It does not reproduce
  /// Keep's colours — the table is what does that.
  static Color _readable(Color colour, ColorScheme colours) {
    final light = colours.brightness == Brightness.light;
    final hsl = HSLColor.fromColor(colour);
    final start = light ? colour : hsl.withLightness(_darkStart).toColor();
    if (_reads(start, colours)) return start;
    final lightness = _whereItReads(
      hsl,
      colours,
      misses: light ? hsl.lightness : _darkStart,
      reads: light ? 1 : 0,
    );
    return hsl.withLightness(lightness).toColor();
  }

  /// The lightness of [hsl] nearest [misses] at which it reads, given
  /// that it misses at [misses] and reads at [reads].
  ///
  /// Readability only grows from [misses] toward [reads]: at a fixed hue
  /// and saturation every channel moves one way with lightness, and
  /// rounding to eight bits keeps that order. So halving the interval
  /// finds the one place it starts. Each step checks the colour as it
  /// will be painted, after rounding, so the answer reads by
  /// construction.
  static double _whereItReads(
    HSLColor hsl,
    ColorScheme colours, {
    required double misses,
    required double reads,
  }) {
    var missing = misses;
    var reading = reads;
    while ((reading - missing).abs() > _lightnessPrecision) {
      final middle = (missing + reading) / 2;
      if (_reads(hsl.withLightness(middle).toColor(), colours)) {
        reading = middle;
      } else {
        missing = middle;
      }
    }
    return reading;
  }

  /// Whether `onSurface` on a control over [fill] clears 4.5:1.
  static bool _reads(Color fill, ColorScheme colours) =>
      _contrast(colours.onSurface, controlSurfaceOf(fill, colours)) >=
      _readableContrast;

  /// WCAG's contrast ratio between two opaque colours.
  static double _contrast(Color one, Color other) {
    final first = one.computeLuminance();
    final second = other.computeLuminance();
    final (high, low) = first > second ? (first, second) : (second, first);
    return (high + 0.05) / (low + 0.05);
  }

  /// Where a colour from outside the table starts in dark. Every hue but
  /// the yellows, about 55 to 75 degrees, reads here; Keep's own eleven
  /// darks sit between 0.15 and 0.32, so this is inside their band.
  static const _darkStart = 0.20;

  /// WCAG's bar for body text, which the app holds every note to.
  static const _readableContrast = 4.5;

  /// How close the search comes to where a colour starts to read: a
  /// tenth of the 0.01 the colour test holds it to, and far below a
  /// step anyone sees.
  static const _lightnessPrecision = 0.001;

  static const _controlStep = 0.07;

  static final _hexShape = RegExp(r'^#[0-9A-Fa-f]{6}$');

  /// The table, keyed by what a record stores. Built once: [swatches] is
  /// const and this is derived from it, so there is no second list to
  /// disagree with.
  static final _byValue = {for (final swatch in swatches) swatch.value: swatch};
}
