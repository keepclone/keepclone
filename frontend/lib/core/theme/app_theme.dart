import 'package:flutter/material.dart';

import 'note_palette.dart';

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

  /// The one rounded shape the editor's chrome uses.
  ///
  /// Shared so an app-bar action and an active style toggle cannot drift
  /// apart: "rounded rectangle" has to be a single recognisable form for the
  /// two to read as the same shape. 12 is Material 3's `medium` corner — a
  /// step above the 8 this app's panels use, which is right for something
  /// smaller and pressable, and unmistakably not a circle beside the action
  /// row.
  static const _roundedControl = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(12)),
  );

  /// The surface a bar paints while the note runs under it.
  ///
  /// One role for both of the editor's bars, so that the app bar and the
  /// bottom strip are one rule seen from two ends rather than two behaviours
  /// that can drift.
  ///
  /// **[noteColour] moves the whole statement onto the note's own colour**
  /// rather than switching it off. A coloured note runs on under its bars
  /// exactly as an uncoloured one does, so the step is taken off the colour
  /// it is stepping over (`NotePalette.barSurfaceOf`); the scheme role below
  /// is what a note with no colour of its own steps over.
  ///
  /// **`surfaceContainerLow` is the token this ought to be and is not.** It
  /// is what a *filled* chip resolves, which is the layer a bar over the note
  /// belongs to. But on this app's amber seed it lands three values off
  /// `surface` in light — a band nobody can see is a band that says nothing,
  /// and saying it is the whole reason this role exists. Google Keep spends
  /// about ten times that step on the same statement. `surfaceContainerHigh`
  /// is the largest step available that still leaves an enabled control's
  /// `surfaceContainerHighest` fill a step above it, so the ladder stays in
  /// order: the note, a bar over it, the pressable things on that bar.
  static Color barSurface(ColorScheme colours, {Color? noteColour}) =>
      noteColour == null
      ? colours.surfaceContainerHigh
      : NotePalette.barSurfaceOf(noteColour, colours);

  /// The editor app bar's background, which is nothing until the note runs
  /// under it.
  ///
  /// A `WidgetStateColor` because that is the hook `AppBar` offers: it
  /// resolves whatever it is given against its own states before falling back
  /// to Material's `surfaceContainer`, so this replaces that default without
  /// replacing the machinery that decides *when* it applies.
  ///
  /// Scoped to the editor rather than put on `ThemeData.appBarTheme`: no
  /// other screen has been asked to behave this way.
  ///
  /// On a note with a [noteColour] the bar wears that colour at rest, which
  /// is what makes the whole screen one surface instead of a coloured panel
  /// between two grey bars.
  static Color editorAppBarBackground(
    ColorScheme colours, {
    Color? noteColour,
  }) => WidgetStateColor.resolveWith(
    (states) => states.contains(WidgetState.scrolledUnder)
        ? barSurface(colours, noteColour: noteColour)
        : noteColour ?? colours.surface,
  );

  /// [theme] with the fill a `Chip` paints behind itself taken away, for a
  /// strip of chips that sits on a note.
  ///
  /// **A `Chip` paints an opaque `canvasColor`, and no chip property reaches
  /// it.** `RawChip` wraps itself in a `Material` with no colour of its own,
  /// and a `Material` of the default `canvas` type falls back to
  /// `ThemeData.canvasColor` — `surface`, under Material 3. Its
  /// `backgroundColor` only reaches the `Ink` inside that, which the M3
  /// defaults leave unset. So on a coloured note the chips would be grey
  /// blobs over it, and taking `canvasColor` away for the subtree is the one
  /// lever there is.
  ///
  /// It costs nothing on a note with no colour: what the chips stop painting
  /// there is the same `surface` the screen behind them already paints.
  static ThemeData chipsWithoutAFill(ThemeData theme) =>
      theme.copyWith(canvasColor: Colors.transparent);

  /// How far [scrolledUnderEdge] reaches back over what is passing under it.
  ///
  /// Short and faint on purpose. Wider or darker and it stops reading as a
  /// shadow and starts reading as a stripe drawn down the row — measured
  /// against Keep, which spends about 3dp and a tenth of the surface's value
  /// on the same statement.
  static const scrolledUnderEdgeWidth = 6.0;

  /// The edge a scrolling row draws where its content passes under a control
  /// that stays put — the formatting row's close button.
  ///
  /// It is drawn on the row rather than under the button, and it is the whole
  /// of the statement: the pinned control has no fill of its own, because a
  /// fill there would read as a style stuck on, and because the thing worth
  /// saying is not "this control is special" but "the row continues under
  /// here". Google Keep says it the same way.
  ///
  /// **Light casts a shadow and dark cannot.** Black over a dark bar is
  /// nothing at all, so in dark this lifts instead — which is not a
  /// workaround but how Material states elevation in dark to begin with.
  /// Both ends of the gradient carry the same channels so the fade goes to
  /// transparent rather than through grey.
  static LinearGradient scrolledUnderEdge(ColorScheme colours) {
    final edge = colours.brightness == Brightness.light
        ? colours.shadow.withValues(alpha: 0.08)
        : colours.onSurface.withValues(alpha: 0.08);
    return LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [edge.withValues(alpha: 0), edge],
    );
  }

  /// The hairline between two groups of controls in one row.
  static Color controlGroupDivider(ColorScheme colours) =>
      colours.outlineVariant;

  /// How much of a ticked line is left standing.
  ///
  /// The dim is applied to the whole row rather than to its text, because
  /// what is done is the item and not the sentence: the checkbox and a
  /// bulleted line's own bullet step back with it, and a checked line with a
  /// full-strength box beside it would read as half switched off.
  ///
  /// 0.65 rather than the half Material spends on something disabled. A
  /// ticked item is still content — it is read back, and it is what
  /// `Uncheck all` puts in front of the user again — so it stays over 4.5:1
  /// against the note in both brightnesses, which half of `onSurface` does
  /// not.
  static const checkedLineOpacity = 0.65;

  /// The box in front of a line while the note shows its checkboxes.
  ///
  /// A step below the text it stands beside, the way Google Keep draws it:
  /// the line is what is being read, and the box is the control on it. It is
  /// not dimmed a second time for a ticked line — [checkedLineOpacity] is
  /// already over the whole row.
  static Color noteCheckbox(ColorScheme colours) => colours.onSurfaceVariant;

  /// The grip a boxed line is dragged by, beside its box.
  ///
  /// The same step below the text [noteCheckbox] takes, and for the same
  /// reason: the two are one gutter of controls in front of a line that is
  /// what the reader is there for. Drawing the handle any quieter than the
  /// box would make the pair read as one control and one decoration.
  static Color noteDragHandle(ColorScheme colours) => colours.onSurfaceVariant;

  /// The caret, in the note's title and in its body alike.
  ///
  /// **A neutral bar read off the note's own text**, never the app's accent.
  /// Google Keep draws `#686868` against black text in light and `#E9EAEE`
  /// against `#FCFCFE` text in dark: in both, the mark is the same neutral
  /// the words are. The amber `primary` this replaces put a coloured stroke
  /// in a note of black text, and the title and the body were free to show
  /// two different ones.
  ///
  /// It is the text's own colour, so it is exactly as legible on a coloured
  /// note as the words already on it
  /// (`doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md`).
  static Color noteCaret(ColorScheme colours) => colours.onSurface;

  /// What a line being dragged casts, so it reads as held above the note
  /// rather than pasted onto it.
  ///
  /// **Two shadows, and the asymmetry is the statement.** A lifted thing is
  /// lit from above, so nearly all of what it casts falls below it and what
  /// shows over the line it has left is a hairline. One even shadow round all
  /// four sides reads as a sticker, not as something held.
  ///
  /// **Faint, and about the same figure [scrolledUnderEdge] spends** — a few
  /// device pixels and roughly a tenth of the surface's value, which is what
  /// Google Keep pays for the same statement. Darker or wider and the row
  /// stops reading as lifted and starts reading as one with a border drawn
  /// round it.
  ///
  /// **Light casts a shadow and dark cannot** — the rule
  /// [scrolledUnderEdge] already follows here too. Black over a dark note is
  /// nothing at all, so in dark the line lifts instead, and fainter still:
  /// a halo states elevation where a shadow cannot, and overstating it turns
  /// the row into a glowing one.
  static List<BoxShadow> liftedLine(ColorScheme colours) {
    final light = colours.brightness == Brightness.light;
    final cast = light ? colours.shadow : colours.onSurface;
    return [
      BoxShadow(
        color: cast.withValues(alpha: light ? 0.10 : 0.06),
        blurRadius: 6,
        offset: const Offset(0, 3),
      ),
      BoxShadow(
        color: cast.withValues(alpha: light ? 0.04 : 0.03),
        blurRadius: 2,
        offset: const Offset(0, -1),
      ),
    ];
  }

  /// The chrome for a control that is filled the whole time it is on screen:
  /// the editor's action row, in circles.
  ///
  /// A builder rather than an entry on [ThemeData.iconButtonTheme], and the
  /// same goes for the three below. A global `iconButtonTheme` would put a
  /// filled background on every `IconButton` in the app — the drawer, the
  /// list, settings — so each group that wants this wraps its own controls in
  /// an `IconButtonTheme` carrying it.
  static IconButtonThemeData circularActions(ColorScheme colours) =>
      IconButtonThemeData(style: _actionStyle(colours, const CircleBorder()));

  /// The same chrome as [circularActions], rounded: the editor's app bar.
  ///
  /// The shape is the whole difference. Where an action sits is what says
  /// which of the two it is, the same way it says whether a fill marks a hit
  /// area or reports a state.
  static IconButtonThemeData roundedActions(ColorScheme colours) =>
      IconButtonThemeData(style: _actionStyle(colours, _roundedControl));

  /// The chrome for a control that is filled only while it is on: the
  /// formatting row's six style toggles.
  ///
  /// Off, it paints nothing and whatever is behind the strip shows through.
  static IconButtonThemeData formattingToggles(ColorScheme colours) =>
      IconButtonThemeData(style: _toggleStyle(colours, on: false));

  /// [formattingToggles] with its fill forced on, whatever the button's own
  /// state.
  ///
  /// It is what clear formatting and close wear for the two moments they
  /// flash. They have no on-state to reach it through, and the flash has to
  /// be the fill a live toggle wears rather than one that merely resembles
  /// it — so it is the same style with `on` decided here instead of read off
  /// the button.
  static IconButtonThemeData litFormattingToggle(ColorScheme colours) =>
      IconButtonThemeData(style: _toggleStyle(colours, on: true));

  /// Fill and foreground for an action, which has no on-state to report.
  ///
  /// Neutral rather than `secondaryContainer`: the seed of this app is amber,
  /// so the accent on eight buttons that mean nothing in particular would
  /// leave the style toggles — the one place "on" has to be visible — with no
  /// colour left to say it with.
  ///
  /// Disabled loses its chrome rather than its contrast: it paints no fill at
  /// all, so the control visibly stops looking pressable, and the icon steps
  /// down one role instead of taking Material's 38% alpha, which does not
  /// reach 4.5:1 in either brightness.
  /// `control_chrome_contrast_test.dart` holds every pair here to that.
  ///
  /// **Nothing, rather than a colour that is nearly the surface.** These
  /// controls sit on a strip that paints [barSurface] while the note runs
  /// under it and `surface` otherwise, so any fixed near-surface fill is the
  /// wrong one half the time — and on a painted strip a fill lighter than the
  /// strip would leave the disabled control the brightest thing in the row.
  static ButtonStyle _actionStyle(ColorScheme colours, OutlinedBorder shape) {
    return ButtonStyle(
      shape: WidgetStatePropertyAll(shape),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? Colors.transparent
            : colours.surfaceContainerHighest,
      ),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? colours.onSurfaceVariant
            : colours.onSurface,
      ),
    );
  }

  /// Fill and foreground for a style toggle, where a fill means "on".
  ///
  /// Nothing in the formatting row is ever disabled — the row is only shown
  /// on a note this device may write — so there is no disabled row to
  /// resolve. [on] forces the selected appearance for a control that has no
  /// selected state of its own; otherwise it is read off the button, which
  /// `IconButton` puts in the state set from `isSelected`.
  static ButtonStyle _toggleStyle(ColorScheme colours, {required bool on}) {
    bool selected(Set<WidgetState> states) =>
        on || states.contains(WidgetState.selected);
    return ButtonStyle(
      shape: const WidgetStatePropertyAll(_roundedControl),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            selected(states) ? colours.secondaryContainer : Colors.transparent,
      ),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            selected(states) ? colours.onSecondaryContainer : colours.onSurface,
      ),
    );
  }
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
