import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/text_markup.dart';

/// The markup strip: H1, H2, Aa, bold, italic, underline and clear
/// formatting, with a fixed close button on the right.
///
/// It takes the place of `EditorBottomBar` rather than opening over it, which
/// is the shape Google Keep uses and the reason the seven controls fit on a
/// phone at all. The row scrolls horizontally; the close button does not,
/// because a control the user has to scroll to in order to get back out is a
/// trap.
///
/// The buttons act on whatever the editor's selection is at the moment of the
/// press. That selection outlives the tap — AppFlowy keeps it on the
/// [EditorState] rather than deriving it from Flutter's focus — so pressing
/// one of these formats the text the user left highlighted.
class MarkupToolbar extends StatefulWidget {
  const MarkupToolbar({
    super.key,
    required this.editorState,
    required this.onClose,
    this.noteColour,
  });

  /// The document being formatted. Taken rather than the `EditorSession`
  /// that owns it, because it is the whole of what this row touches — which
  /// lets the row be driven from a test with no note, no database and no
  /// sync module, the way `EditorBottomBar` beside it can.
  final EditorState editorState;

  final VoidCallback onClose;

  /// What the note is painting, or null when it has no colour. A lit toggle
  /// is a step off it, so "on" stays sayable on a swatch the scheme's own
  /// near-surface roles disappear into.
  final Color? noteColour;

  @override
  State<MarkupToolbar> createState() => _MarkupToolbarState();
}

class _MarkupToolbarState extends State<MarkupToolbar> {
  /// Owned here rather than by the scrolling row, because two things outside
  /// that row read it: the scrollbar over it, and the close button, which has
  /// to know whether anything is still hidden underneath itself.
  final ScrollController _controller = ScrollController();

  /// Whether any control is still hidden to the right of the close button.
  ///
  /// Starts false and is corrected on the first frame: a row narrow enough to
  /// fit has nothing under the close button and must not claim it does, and
  /// asking the controller before layout would ask a position that does not
  /// exist yet.
  bool _moreToTheRight = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_readScrollExtent);
    WidgetsBinding.instance.addPostFrameCallback((_) => _readScrollExtent());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Recomputes [_moreToTheRight] from the row's own metrics.
  ///
  /// Called on every scroll *and* once after layout, because the answer
  /// changes without a scroll: rotating the device, or the strip narrowing,
  /// moves the end of the row without moving the offset.
  void _readScrollExtent() {
    if (!_controller.hasClients) return;
    final hidden = _controller.position.extentAfter > 0;
    if (hidden == _moreToTheRight) return;
    setState(() => _moreToTheRight = hidden);
  }

  @override
  Widget build(BuildContext context) {
    final markup = TextMarkup(widget.editorState);
    final colours = Theme.of(context).colorScheme;
    final chrome = AppTheme.formattingToggles(
      colours,
      noteColour: widget.noteColour,
    );
    // The same `SafeArea`/`Padding` wrapper the action row uses, and for the
    // same reasons, so the two rows still swap into an identically shaped
    // strip that paints nothing of its own. Here a fill already means
    // something — a style is on — which is why this row gets the toggle
    // chrome rather than the action row's permanent one.
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: IconButtonTheme(
          data: chrome,
          child: Row(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    // Rebuilt on both of the things a button state is read
                    // from: the selection, which `EditorState.apply`
                    // reassigns at the end of every transaction, and the
                    // pending style a caret carries.
                    ListenableBuilder(
                      listenable: Listenable.merge([
                        widget.editorState.selectionNotifier,
                        widget.editorState.toggledStyleNotifier,
                      ]),
                      builder: (context, _) => _MarkupButtons(
                        markup: markup,
                        controller: _controller,
                        noteColour: widget.noteColour,
                      ),
                    ),
                    // Over the row's own last few pixels, not beside them, so
                    // it takes no width and the spacing at the end of the
                    // scroll is the spacing every other pair of controls has.
                    if (_moreToTheRight)
                      const Positioned(
                        top: 0,
                        bottom: 0,
                        right: 0,
                        child: _ScrolledUnderEdge(),
                      ),
                  ],
                ),
              ),
              // Pinned outside the scroll view, and wearing nothing the other
              // controls do not: a control the user has to scroll to in order
              // to get back out is a trap, but a fill on it in this row would
              // read as a style stuck on.
              _FlashOnPress(
                tooltip: 'Close formatting',
                icon: const Icon(
                  Icons.close,
                  semanticLabel: 'Close formatting',
                ),
                onPressed: widget.onClose,
                noteColour: widget.noteColour,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The seven controls, in the order the product spec lists them, scrolling
/// under the close button.
///
/// The scrollbar is the plain fading one: it reports where in the row the
/// user is *while they are moving through it* and then gets out of the way,
/// which is all a row of eight controls needs.
class _MarkupButtons extends StatelessWidget {
  const _MarkupButtons({
    required this.markup,
    required this.controller,
    required this.noteColour,
  });

  final TextMarkup markup;
  final ScrollController controller;

  /// Carried only for the flashing control at the end of the row, which
  /// builds a theme of its own rather than inheriting the strip's.
  final Color? noteColour;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return Scrollbar(
      controller: controller,
      child: SingleChildScrollView(
        controller: controller,
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final style in BlockStyle.values)
              _BlockStyleButton(style: style, markup: markup),
            // What a paragraph is, and what a run of characters is, are two
            // different questions, and the row answers them in that order.
            // The hairline says so; it carries no space of its own, so the
            // buttons on either side keep the spacing every other pair has.
            _GroupDivider(colour: AppTheme.controlGroupDivider(colours)),
            for (final style in CharacterStyle.values)
              _CharacterStyleButton(style: style, markup: markup),
            _FlashOnPress(
              tooltip: 'Clear formatting',
              icon: const Icon(
                Icons.format_clear,
                semanticLabel: 'Clear formatting',
              ),
              onPressed: markup.clearFormatting,
              noteColour: noteColour,
            ),
          ],
        ),
      ),
    );
  }
}

/// A hairline between two groups of controls in one row.
class _GroupDivider extends StatelessWidget {
  const _GroupDivider({required this.colour});

  static const height = 24.0;

  final Color colour;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 1,
      height: height,
      child: ColoredBox(color: colour),
    );
  }
}

/// The mark at the right end of the scrolling row, saying that the controls
/// carry on underneath the close button.
///
/// **It is the whole of the affordance and only shows while it is true.**
/// With the row scrolled fully right there is nothing underneath, and an edge
/// that shadows nothing would say there is more to see. It runs the full
/// height of the row rather than [_GroupDivider]'s 24, because the two marks
/// in this row say different things: one groups controls, this one is where
/// the row is cut off.
class _ScrolledUnderEdge extends StatelessWidget {
  const _ScrolledUnderEdge();

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return IgnorePointer(
      // Never in front of the last visible control: this sits over the row's
      // own final pixels, which are a button's as often as not.
      child: SizedBox(
        width: AppTheme.scrolledUnderEdgeWidth,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: AppTheme.scrolledUnderEdge(colours),
          ),
        ),
      ),
    );
  }
}

/// One of the three paragraph styles, labelled the way Keep labels them.
///
/// A label rather than an icon because that is what the styles are called on
/// screen — "H1" says more than any glyph for it would — and because Material
/// has no heading icons to reach for.
class _BlockStyleButton extends StatelessWidget {
  const _BlockStyleButton({required this.style, required this.markup});

  final BlockStyle style;
  final TextMarkup markup;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: style.tooltip,
      isSelected: markup.isBlockStyleActive(style),
      onPressed: () => markup.toggleBlockStyle(style),
      // `IconButton` colours an `Icon` child through an `IconTheme` a `Text`
      // does not read, and it sets no default text style at all, so the label
      // states the colour the chrome gives the three icons beside it. One
      // role rather than two, because `AppTheme._toggleStyle` now says "on"
      // with its fill alone; drifting from it leaves the row with three
      // buttons in one colour and three in another.
      icon: Text(
        style.label,
        // "H1" is what the row says and what a sighted user reads; a screen
        // reader gets the words behind it.
        semanticsLabel: style.tooltip,
        style: TextStyle(color: colours.onSurface, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _CharacterStyleButton extends StatelessWidget {
  const _CharacterStyleButton({required this.style, required this.markup});

  final CharacterStyle style;
  final TextMarkup markup;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: style.tooltip,
      isSelected: markup.isCharacterStyleActive(style),
      icon: Icon(style.icon, semanticLabel: style.tooltip),
      onPressed: () => markup.toggleCharacterStyle(style),
    );
  }
}

/// A control with no on-state, which answers a press by flashing the fill a
/// live toggle wears — twice, quickly — and going bare again.
///
/// Both controls that use it sit in this row, where a permanent fill would
/// read as a style that is stuck on. Bare is right at rest, but bare with no
/// acknowledgement would make these the only two controls on the screen that
/// answer a press with nothing, and clear formatting on an unformatted
/// selection changes nothing else visible to answer with. Two flashes rather
/// than one, because one is indistinguishable from a toggle that turned on
/// and straight off again.
///
/// **The flash is feedback and never a gate.** [onPressed] runs at the moment
/// of the press and the animation runs beside it; pressing again while one is
/// running restarts it rather than queueing. Material's own ripple stays —
/// it begins on touch-down and reports *where* the finger landed, which is a
/// different statement from "that press did something".
class _FlashOnPress extends StatefulWidget {
  const _FlashOnPress({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.noteColour,
  });

  final String tooltip;
  final Widget icon;
  final VoidCallback onPressed;

  /// What the note is painting, so the flash is the fill a live toggle in
  /// this row wears rather than one that merely resembles it.
  final Color? noteColour;

  @override
  State<_FlashOnPress> createState() => _FlashOnPressState();
}

class _FlashOnPressState extends State<_FlashOnPress>
    with SingleTickerProviderStateMixin {
  /// Visible, then dark, twice — 280ms in all, which is what "very quickly"
  /// was asked to mean. Hard steps rather than a fade, on purpose: this is an
  /// answer, not a transition.
  ///
  /// The steps land hard without anything being asked of Material.
  /// `_MaterialInterior` tweens elevation, shadow, surface tint and shape
  /// over `ButtonStyle.animationDuration`, but takes its *colour* straight
  /// from the widget (`material/material.dart`), so there is no 200ms fade
  /// here to turn off — and nothing to reach for if the flash ever looks
  /// soft, because it will not be that.
  static const _visible = Duration(milliseconds: 60);
  static const _dark = Duration(milliseconds: 20);
  static const _flashes = 2;

  late final AnimationController _controller = AnimationController(
    duration: (_visible + _dark) * _flashes,
    vsync: this,
    // Resting at the *end* of the sequence, not its start. A `TweenSequence`
    // evaluates to its first value at 0, so a controller left there would
    // leave this button filled for its whole life.
    value: 1,
  );

  late final Animation<double> _lit = TweenSequence<double>([
    for (var flash = 0; flash < _flashes; flash++) ...[
      TweenSequenceItem(
        tween: ConstantTween(1),
        weight: _visible.inMilliseconds.toDouble(),
      ),
      TweenSequenceItem(
        tween: ConstantTween(0),
        weight: _dark.inMilliseconds.toDouble(),
      ),
    ],
  ]).animate(_controller);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _press() {
    widget.onPressed();
    _controller.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    final button = IconButton(
      tooltip: widget.tooltip,
      icon: widget.icon,
      onPressed: _press,
    );
    return AnimatedBuilder(
      animation: _lit,
      // The button is built once, above the builder, and only the theme over
      // it is rebuilt — which is the same reason the flash cannot disturb
      // what the press is doing.
      child: button,
      builder: (context, child) {
        final lit = _lit.value > 0.5;
        final chrome = lit
            ? AppTheme.litFormattingToggle(
                colours,
                noteColour: widget.noteColour,
              )
            : AppTheme.formattingToggles(
                colours,
                noteColour: widget.noteColour,
              );
        return IconButtonTheme(data: chrome, child: child!);
      },
    );
  }
}

extension on BlockStyle {
  String get label => switch (this) {
    BlockStyle.heading1 => 'H1',
    BlockStyle.heading2 => 'H2',
    BlockStyle.body => 'Aa',
  };

  String get tooltip => switch (this) {
    BlockStyle.heading1 => 'Heading 1',
    BlockStyle.heading2 => 'Heading 2',
    BlockStyle.body => 'Body text',
  };
}

extension on CharacterStyle {
  IconData get icon => switch (this) {
    CharacterStyle.bold => Icons.format_bold,
    CharacterStyle.italic => Icons.format_italic,
    CharacterStyle.underline => Icons.format_underlined,
  };

  String get tooltip => switch (this) {
    CharacterStyle.bold => 'Bold',
    CharacterStyle.italic => 'Italic',
    CharacterStyle.underline => 'Underline',
  };
}
