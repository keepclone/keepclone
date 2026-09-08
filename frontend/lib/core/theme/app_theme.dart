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

  /// The surface a bar paints while an uncoloured note runs under it.
  ///
  /// One role for both of the editor's bars, so that the app bar and the
  /// bottom strip are one rule seen from two ends rather than two behaviours
  /// that can drift.
  ///
  /// **A coloured note has no bar surface at all**, which is why there is no
  /// note colour to hand this. Both bars wear the note flat there and the
  /// step becomes the control's ([controlSurface]) — there is room over a
  /// swatch for one rung, and a bar that spent it would leave the controls
  /// on it unreadable (`B025`). This role is what a note with no colour of
  /// its own steps over.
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
  static Color barSurface(ColorScheme colours) => colours.surfaceContainerHigh;

  /// The fill every filled control in the editor wears.
  ///
  /// One expression for the app bar's rounded actions, the strip's circles
  /// and a style toggle that is on, so that the three cannot drift apart —
  /// the difference between them is *when* the fill is painted and what
  /// shape it takes, never which colour it is.
  ///
  /// On a note with a [noteColour] it is a step off that colour rather than
  /// a scheme role, because the whole screen is wearing the note and a grey
  /// pill on green is the app's colour showing through the note's
  /// (`doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md`).
  /// `surfaceContainerHighest` is the same statement where there is no
  /// colour to make it in.
  static Color controlSurface(ColorScheme colours, {Color? noteColour}) =>
      noteColour == null
      ? colours.surfaceContainerHighest
      : NotePalette.controlSurfaceOf(noteColour, colours);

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
  /// **On a note with a [noteColour] it paints nothing in either state**, so
  /// what shows through is whatever the screen behind it is painting — the
  /// note's colour today, and a background image when there is one. That is
  /// the reason it is transparent rather than the colour itself: a bar that
  /// painted an opaque step could not show an image through, and Keep's
  /// bars do (`B025`).
  ///
  /// It costs nothing on screen today, because `Scaffold` wraps its whole
  /// layout — this bar included — in a `Material` of its `backgroundColor`,
  /// which the editor already sets to the note's colour.
  static Color editorAppBarBackground(
    ColorScheme colours, {
    Color? noteColour,
  }) => WidgetStateColor.resolveWith(
    (states) => noteColour != null
        ? Colors.transparent
        : states.contains(WidgetState.scrolledUnder)
        ? barSurface(colours)
        : colours.surface,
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

  /// The control that takes one checklist line away, at the end of its row.
  ///
  /// The same step below the text the gutter's two controls take, and for
  /// the same reason: it is a third control on a line the reader is there
  /// to read, and one of the three drawn louder than the others would read
  /// as the thing to press.
  static Color noteLineClear(ColorScheme colours) => colours.onSurfaceVariant;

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
  static IconButtonThemeData circularActions(
    ColorScheme colours, {
    Color? noteColour,
  }) => IconButtonThemeData(
    style: _actionStyle(colours, const CircleBorder(), noteColour),
  );

  /// The same chrome as [circularActions], rounded: the editor's app bar.
  ///
  /// The shape is the whole difference. Where an action sits is what says
  /// which of the two it is, the same way it says whether a fill marks a hit
  /// area or reports a state.
  static IconButtonThemeData roundedActions(
    ColorScheme colours, {
    Color? noteColour,
  }) => IconButtonThemeData(
    style: _actionStyle(colours, _roundedControl, noteColour),
  );

  /// The chrome for a control that is filled only while it is on: the
  /// formatting row's six style toggles.
  ///
  /// Off, it paints nothing and whatever is behind the strip shows through.
  static IconButtonThemeData formattingToggles(
    ColorScheme colours, {
    Color? noteColour,
  }) => IconButtonThemeData(
    style: _toggleStyle(colours, on: false, noteColour: noteColour),
  );

  /// [formattingToggles] with its fill forced on, whatever the button's own
  /// state.
  ///
  /// It is what clear formatting and close wear for the two moments they
  /// flash. They have no on-state to reach it through, and the flash has to
  /// be the fill a live toggle wears rather than one that merely resembles
  /// it — so it is the same style with `on` decided here instead of read off
  /// the button.
  static IconButtonThemeData litFormattingToggle(
    ColorScheme colours, {
    Color? noteColour,
  }) => IconButtonThemeData(
    style: _toggleStyle(colours, on: true, noteColour: noteColour),
  );

  /// The chrome for a control that fills nothing at all: the checkbox menu,
  /// at the corner of the note's own title.
  ///
  /// A builder for the reason the four above are, and stated here rather
  /// than left to Material's defaults because those are wrong for this one:
  /// an unwrapped `IconButton` draws its glyph in `onSurfaceVariant`, a step
  /// below the note's text. A control standing on the note with nothing
  /// under it is read against that text, so it is drawn in exactly what the
  /// text is drawn in.
  ///
  /// It takes no `noteColour`: the note is what it stands on rather than
  /// something it steps off, which is the whole difference between this and
  /// [roundedActions]. Disabled it steps down the one role it has left,
  /// since there is no fill for it to give up.
  static IconButtonThemeData bareGlyphs(ColorScheme colours) =>
      IconButtonThemeData(
        style: ButtonStyle(
          backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? colours.onSurfaceVariant
                : colours.onSurface,
          ),
        ),
      );

  /// Fill and foreground for an action, which has no on-state to report.
  ///
  /// Neutral rather than `secondaryContainer`: the seed of this app is amber,
  /// so the accent on eight buttons that mean nothing in particular would
  /// leave the style toggles — the one place "on" has to be visible — with no
  /// colour left to say it with. On a coloured note the same reasoning picks
  /// the note's own step ([controlSurface]) over the scheme's grey.
  ///
  /// Disabled loses its contrast either way, stepping the icon down one role
  /// rather than taking Material's 38% alpha, which does not reach 4.5:1 in
  /// either brightness. `control_chrome_contrast_test.dart` holds every pair
  /// here to that.
  ///
  /// **Whether it also loses its fill depends on where that fill came from.**
  /// On an uncoloured note these controls sit on a strip that paints
  /// [barSurface] while the note runs under it and `surface` otherwise, so a
  /// fixed near-surface fill is the wrong one half the time and a fill
  /// lighter than a painted strip would leave the disabled control the
  /// brightest thing in the row — it paints none. On a coloured note the fill
  /// *is* derived from what is behind it and the strip is only ever the note,
  /// so the pill stays and only the glyph fades, which is how Keep draws it.
  static ButtonStyle _actionStyle(
    ColorScheme colours,
    OutlinedBorder shape,
    Color? noteColour,
  ) {
    final fill = controlSurface(colours, noteColour: noteColour);
    return ButtonStyle(
      shape: WidgetStatePropertyAll(shape),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled) && noteColour == null
            ? Colors.transparent
            : fill,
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
  ///
  /// **The fill is [controlSurface] and never the app's accent.** A fixed
  /// neutral is what Keep draws, and it is measurably wrong on this palette:
  /// `surfaceContainerHighest` lands inside the invisible band of Fog,
  /// Blossom and Clay in light and of Dusk in dark, which would leave "on"
  /// unsayable on four of the eleven. Deriving the fill from the note is what
  /// keeps it sayable on all of them, and it is the same rung an action wears
  /// — the two rows are alternatives and never on screen together, so there
  /// is nothing for them to be confused with.
  ///
  /// One foreground for both states, because the fill is now the whole of
  /// what "on" says.
  static ButtonStyle _toggleStyle(
    ColorScheme colours, {
    required bool on,
    Color? noteColour,
  }) {
    bool selected(Set<WidgetState> states) =>
        on || states.contains(WidgetState.selected);
    final fill = controlSurface(colours, noteColour: noteColour);
    return ButtonStyle(
      shape: const WidgetStatePropertyAll(_roundedControl),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => selected(states) ? fill : Colors.transparent,
      ),
      foregroundColor: WidgetStatePropertyAll(colours.onSurface),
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
