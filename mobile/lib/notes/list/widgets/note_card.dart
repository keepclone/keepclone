import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart' as core;
import '../../colour/note_palette.dart';
import '../../pictures/attachment_box_plan.dart';
import '../../pictures/attachment_tile.dart';
import '../preview/card_preview_plan.dart';
import '../preview/card_preview_view.dart';

/// Every number a card's height is made of, and the two rules that bound
/// the parts of it that are text.
///
/// **The card is described twice** — once by the widgets below, once by
/// `../layout/note_card_metrics.dart`, which has to know how tall a card
/// will be before the card exists. The list's layout is wrong the moment
/// the two descriptions disagree, and the symptom is cards overlapping
/// on screen. A constant that exists once cannot disagree with itself,
/// so every number either side needs lives here and neither side writes
/// its own.
///
/// **The preview and the collage are the exceptions, and are described
/// once.** Each is a plan worked out by the metric and handed to the
/// card, so the rows the list packed and the rows the card drew are the
/// same rows.
abstract final class NoteCardGeometry {
  /// The [Card]'s own margin, set on the widget rather than left to
  /// `CardTheme`, so that theming the app cannot move the list
  /// underneath its own prediction.
  static const margin = EdgeInsets.all(4);

  static const padding = EdgeInsets.all(12);

  /// Between the title row and the preview.
  static const titleGap = 4.0;

  /// Between the preview and the label strip. There only when there is a
  /// strip — which is labels, something on the note to play, or a copy
  /// mark.
  static const labelStripGap = 8.0;

  /// How many rows of a note's collage this card draws, and therefore
  /// how many pictures fit on one: three to a row, so six.
  ///
  /// What is past it is drawn nowhere and said nothing about — no "+n",
  /// which is Keep's own answer.
  static const attachmentGridRows = 2;

  /// The round play icon's box, which leads the strip, after any copy
  /// chip, on a note holding something that is not a picture.
  ///
  /// Under a chip's height at every text scale, so it never sets the
  /// height of a run it shares with one. It does not grow with the
  /// system font scale: [Icon] leaves `applyTextScaling` off.
  static const playIconSize = 24.0;

  /// What a card calls a note with no title. The core answers an empty
  /// title as an empty string and says nothing about a placeholder —
  /// the wording is the shell's.
  static const untitled = 'Untitled note';

  /// How much of a note's preview this card has room for: ten wrapped
  /// lines of a text note, or ten items of a checklist, each wrapping to
  /// three.
  ///
  /// What is decided here is that this card spends the whole of what the
  /// core sent and draws the two rows past the items.
  ///
  /// The title has no such bound. It wraps for as many lines as it takes
  /// and never fades out, which is what Keep does and what makes a
  /// long-titled note a tall card.
  static const previewBounds = CardPreviewBounds(maxLines: 10, maxItemLines: 3);

  /// Three entries, each at worst on a row of its own. This is what
  /// bounds the strip's height, and with it the card's.
  static const maxLabelEntries = 3;

  /// One gap between two chips, whether they sit side by side or on rows
  /// of their own: a [Wrap] leaves `runSpacing` at zero unless it is
  /// told otherwise, and a wrapped row lands flush against the one above
  /// it.
  static const labelGap = 4.0;

  /// A label chip's own box, set here rather than taken from Material's
  /// defaults for the same reason [margin] is: [labelChipSize] predicts
  /// this chip, and a default the app does not own would drift under it.
  static const labelChipPadding = EdgeInsets.all(8);
  static const labelChipLabelPadding = EdgeInsets.symmetric(horizontal: 8);
  static const labelChipDensity = VisualDensity.compact;

  /// The chip's outline, which costs a pixel on every side because a
  /// shape's stroke is drawn *inside* the box it is given: `Ink` pads its
  /// child by the decoration's `dimensions`, so the border is layout,
  /// not paint.
  static const labelChipBorderWidth = 1.0;

  /// Material's floor for a chip's content box, which is `_kChipHeight`
  /// and private. Mirrored here because [labelChipSize] cannot ask for
  /// it; the prediction test is what notices if a Flutter release moves
  /// it.
  static const _materialChipContentFloor = 32.0;

  /// What a [Chip] measures around a label of [labelSize], under the
  /// settings above.
  ///
  /// Material's own arithmetic: the content box is the larger of its
  /// floor and the label, the density adjustment is applied at half
  /// strength, the padding goes on next and the outline last. The width
  /// carries no density adjustment — `_RenderChip` only ever applies the
  /// vertical half of it.
  static Size labelChipSize(Size labelSize) {
    final content = math.max(
      _materialChipContentFloor -
          labelChipPadding.vertical +
          labelChipLabelPadding.vertical,
      labelSize.height + labelChipLabelPadding.vertical,
    );
    final density = labelChipDensity.baseSizeAdjustment;
    const outline = labelChipBorderWidth * 2;
    return Size(
      labelSize.width +
          labelChipLabelPadding.horizontal +
          labelChipPadding.horizontal +
          outline,
      content + density.dy / 2 + labelChipPadding.vertical + outline,
    );
  }

  /// What the strip renders for [labels], in order: names, and the count
  /// of the ones there was no room for.
  ///
  /// The one description of the strip's contents. The names and their
  /// order are the core's, resolved through the alias chain before they
  /// reach here; what is decided here is that past [maxLabelEntries]
  /// there is no room on a card, so the last entry stops being a label
  /// and becomes the count of those that are not shown.
  static List<String> labelStripEntries(List<String> labels) {
    // A note with no labels is most notes, and this runs per card on
    // every recompute: the constant costs no allocation at all.
    if (labels.isEmpty) return const [];
    if (labels.length <= maxLabelEntries) return labels;
    final shown = labels.take(maxLabelEntries - 1);
    final hidden = labels.length - maxLabelEntries + 1;
    return [...shown, 'and $hidden more'];
  }

  /// What the copy chip says, which is the strip's first entry while
  /// the core answers a mark (ADR-0027), and is measured as a label
  /// chip with these words would be. It is outside [maxLabelEntries]:
  /// the mark is a fact about the note, not one of its labels.
  ///
  /// Keep has no kept copies, so nothing here is Keep's wording. One
  /// phrase per side and none per cause: a card only has to tell the
  /// two notes apart, and the editor says why.
  static String copyNoticeWords(core.CardCopyNotice notice) => switch (notice) {
    core.CardCopyNotice.keptCopy => 'Kept copy',
    core.CardCopyNotice.hasKeptCopy => 'Has a kept copy',
  };
}

/// A note's card in the list: the space its pictures take, a title, the
/// note's own text as the editor renders it, up to three of its labels,
/// and a chip while it is a kept copy or has one.
///
/// **That is everything it shows.** It carries no control to pin or
/// archive the note, and says nothing about either state: both are the
/// editor's, one tap away, and the batch bar's over a selection. Keep's
/// cards carry neither control either. What says a note is pinned is the
/// section it sits in, which is the core's `pinned_count` and never this
/// card's own flag.
///
/// Everything it draws comes from the one `Card` the core answered and
/// the two plans measured for it, and it reads nothing else. That is
/// what makes a card's height knowable before it is built, which is what
/// the list's layout needs.
///
/// **It is handed its plans rather than working them out.** Measuring in
/// `build()` would be a second description of the preview and a second
/// set of `TextPainter`s per card; the metric that said how tall this
/// card would be already has the answer.
///
/// **The collage is drawn to the card's edges, as Keep's and the
/// editor's are.** It sits flush with the card's top and sides, the
/// rounded corners clip it, and the border lies over it; the text rows
/// below keep the card's whole padding, so the title sits that padding
/// below the pictures.
///
/// **Its height is a function of what it shows, never of the box it is
/// given.** The column is a fixed set of rows — the collage, the title,
/// the preview, the label strip — none of them stretched to fill what is
/// left. A flexible child anywhere on the vertical axis would make that
/// untrue silently, and the list's layout wrong with it.
///
/// **A colour is this card's surface and never a row of it.** That is
/// what keeps a coloured card and an uncoloured one with the same
/// content exactly as tall as each other, so nothing about colour
/// reaches the prediction.
///
/// **Every card is flat**, coloured or not, in both brightnesses, as
/// Keep's are. The one card with a shadow is the copy in the hand
/// ([inHand]), so a shadow on screen means a card being moved.
class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.card,
    required this.preview,
    required this.attachments,
    required this.onTap,
    this.selected = false,
    this.inHand = false,
    this.onLongPressStart,
    this.onLongPressMoveUpdate,
    this.onLongPressEnd,
    this.onLongPressCancel,
  });

  final core.Card card;

  /// What this card draws for the note's text, already measured at this
  /// card's own width, scale and theme.
  final CardPreviewPlan preview;

  /// The collage's space, already packed at this card's own width — the
  /// whole surface, not the padded width the text takes — and bounded
  /// at [NoteCardGeometry.attachmentGridRows].
  final AttachmentBoxPlan attachments;

  final VoidCallback onTap;

  /// Whether the card is in the selection, which is a border and nothing
  /// else.
  ///
  /// **Selection is not a layout input.** The border is the side of the
  /// card's own shape, which a `Material` strokes inside the box it was
  /// given, so a selected card is exactly as tall as an unselected one
  /// and [NoteCardGeometry] never hears about it.
  final bool selected;

  /// Whether this is the copy that follows the finger during a drag in
  /// the manual order, which is lifted off the list by a shadow.
  ///
  /// Never a card in the list: the one being moved leaves an empty slot
  /// there, and every other card stays flat. A shadow is paint, so the
  /// lifted card is as tall as the one it copies.
  final bool inHand;

  /// The long press that starts a selection.
  ///
  /// Hung off one `GestureDetector` rather than `InkWell.onLongPress`:
  /// a detector builds a single long-press recognizer for the whole
  /// `onLongPress*` family, so dragging a card adds its move and end to
  /// the recognizer that selects rather than a second one that loses
  /// the gesture arena to it.
  final GestureLongPressStartCallback? onLongPressStart;

  /// The finger moving while the card is held, which is how a drag
  /// starts and follows. Null where no drag is offered.
  final GestureLongPressMoveUpdateCallback? onLongPressMoveUpdate;

  /// The finger lifting after a long press: a drop, when there was a
  /// drag. Null where no drag is offered.
  final GestureLongPressEndCallback? onLongPressEnd;

  /// The system taking the pointer mid-press — a home or back gesture,
  /// a call, the screen going off. A held card is dropped nowhere. The
  /// recognizer reports this and never [onLongPressEnd].
  final VoidCallback? onLongPressCancel;

  /// The corner Material 3 gives a card. Stated because a selected card
  /// has to name its shape to carry a side, and an unselected one wears
  /// the same shape so that the two differ by the border alone.
  static const _cornerRadius = 12.0;

  static const _selectedBorderWidth = 2.0;

  /// How far the card in the hand is lifted: `RowInHand`'s, the
  /// checklist row in the hand, so a card and a row picked up read as
  /// the same act. Stated again rather than shared, because the list
  /// may not reach the editor's drag.
  static const inHandElevation = 6.0;

  /// How strong the card in the hand's halo is in dark, of the text's
  /// colour: `RowInHand`'s too. Black under a card on a near-black
  /// ground is nothing at all, so dark lifts it with a faint light.
  static const inHandDarkHalo = 0.35;

  /// The selection's border, or else a hairline round a note with no
  /// fill of its own, in both brightnesses. The card's default container
  /// is a step from the ground too small to see in dark and a faint one
  /// in light, and the card has no shadow to set it off; the line does,
  /// as Keep's does.
  BorderSide _side(ColorScheme scheme, Color? fill) {
    if (selected) {
      return BorderSide(color: scheme.primary, width: _selectedBorderWidth);
    }
    if (fill == null) return BorderSide(color: scheme.outlineVariant);
    return BorderSide.none;
  }

  double get _elevation => inHand ? inHandElevation : 0;

  /// The shadow's colour, which only the card in the hand casts: the
  /// scheme's own in light, the halo in dark.
  Color _shadowColour(ColorScheme scheme) =>
      scheme.brightness == Brightness.light
      ? scheme.shadow
      : scheme.onSurface.withValues(alpha: inHandDarkHalo);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fill = NotePalette.surfaceOf(card.colour, theme.colorScheme);
    // Resolved once, so a tile not drawn yet and the play mark on the
    // same card cannot disagree about the colour they stand on.
    final control = fill == null
        ? null
        : NotePalette.controlSurfaceOf(fill, theme.colorScheme);
    return Semantics(
      // A border is a state only a sighted person can read.
      selected: selected,
      child: GestureDetector(
        onLongPressStart: onLongPressStart,
        onLongPressMoveUpdate: onLongPressMoveUpdate,
        onLongPressEnd: onLongPressEnd,
        onLongPressCancel: onLongPressCancel,
        child: Card(
          margin: NoteCardGeometry.margin,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_cornerRadius),
            side: _side(theme.colorScheme, fill),
          ),
          color: fill,
          // The collage lies flush with the card's top and sides, and the
          // rounded corners are what trim it. The border stays on the
          // foreground, so the hairline and the selection lie over the
          // picture as Keep's hairline does.
          clipBehavior: Clip.antiAlias,
          elevation: _elevation,
          shadowColor: _shadowColour(theme.colorScheme),
          // Cleared so the card paints the swatch rather than something near
          // it. `Material` blends `surfaceTintColor` in at the card's
          // elevation, and a colour that is nearly the one asked for is
          // invisible in light and enough to miss a contrast bar in dark.
          surfaceTintColor: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (attachments.rows.isNotEmpty)
                  ReservedAttachmentBoxes(plan: attachments, surface: control),
                Padding(
                  padding: NoteCardGeometry.padding,
                  child: _TextRows(
                    card: card,
                    preview: preview,
                    plays: attachments.holdsSomethingToPlay,
                    surface: control,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Everything on a card below its collage — the title, the preview and
/// the label strip — which is what the card's padding goes round.
class _TextRows extends StatelessWidget {
  const _TextRows({
    required this.card,
    required this.preview,
    required this.plays,
    required this.surface,
  });

  final core.Card card;
  final CardPreviewPlan preview;

  /// Whether the note holds something the collage does not draw.
  final bool plays;

  /// The card's control surface, which the play mark wears; null on
  /// Default ([_PlayIcon.surface]).
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          card.title.isEmpty ? NoteCardGeometry.untitled : card.title,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: NoteCardGeometry.titleGap),
        CardPreviewView(plan: preview),
        if (card.labels.isNotEmpty || plays || card.copyNotice != null) ...[
          const SizedBox(height: NoteCardGeometry.labelStripGap),
          _LabelStrip(
            labels: card.labels,
            plays: plays,
            copyNotice: card.copyNotice,
            surface: surface,
          ),
        ],
      ],
    );
  }
}

/// The note's pictures, each in the box it was given.
///
/// The boxes are exactly the ones `AttachmentBoxPlan` reserved, so the
/// card is the height the list packed it at both before the pictures
/// are fetched and after — which is why the space is computed here and
/// the bytes arrive later. A tile answers no tap: a tap anywhere on a
/// card opens the note.
class ReservedAttachmentBoxes extends StatelessWidget {
  const ReservedAttachmentBoxes({super.key, required this.plan, this.surface});

  final AttachmentBoxPlan plan;

  /// The card's control surface, which a tile not drawn yet wears, as
  /// the editor's does over the same note; null on Default
  /// ([AttachmentTile.surface]). Paint, so never a term in the height.
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < plan.rows.length; index++) ...[
          if (index > 0) const SizedBox(height: AttachmentBoxGeometry.gap),
          Row(
            children: [
              for (var box = 0; box < plan.rows[index].boxes.length; box++) ...[
                if (box > 0) const SizedBox(width: AttachmentBoxGeometry.gap),
                SizedBox.fromSize(
                  size: plan.rows[index].boxes[box].size,
                  child: AttachmentTile(
                    attachment: plan.rows[index].boxes[box].attachment,
                    size: plan.rows[index].boxes[box].size,
                    surface: surface,
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

/// The note's labels, at most three entries of them.
///
/// Past three there is no room on a card, so the third entry stops being
/// a label and becomes the count of the ones that are not shown. It is a
/// chip like the others: nothing on this strip is a control, so a chip
/// there promises nothing the labels beside it do not, and a bare line
/// of text among chips reads as a mistake rather than as the summary it
/// is.
///
/// **The strip clears `canvasColor`**, because a `Chip` paints an opaque
/// one behind itself whatever its own `backgroundColor` says — grey
/// blobs over a coloured card. Nothing here is a control, so nothing
/// here has a fill to justify but the copy chip, whose fill is what
/// tells it from a label.
class _LabelStrip extends StatelessWidget {
  const _LabelStrip({
    required this.labels,
    required this.plays,
    required this.copyNotice,
    required this.surface,
  });

  final List<String> labels;

  /// Whether the note holds something the collage does not draw, which
  /// the strip shows one play icon for, after any copy chip.
  final bool plays;

  /// The core's copy mark, which leads the strip as a filled chip.
  final core.CardCopyNotice? copyNotice;

  /// The card's control surface, for the play icon; null on Default
  /// ([_PlayIcon.surface]).
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final copyNotice = this.copyNotice;
    return Theme(
      data: Theme.of(context).copyWith(canvasColor: Colors.transparent),
      child: Wrap(
        spacing: NoteCardGeometry.labelGap,
        runSpacing: NoteCardGeometry.labelGap,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (copyNotice != null) _CopyChip(notice: copyNotice),
          if (plays) _PlayIcon(surface: surface),
          for (final entry in NoteCardGeometry.labelStripEntries(labels))
            _LabelChip(text: entry),
        ],
      ),
    );
  }
}

/// Says the note is a kept copy, or has one, while the copy's notice
/// stands (ADR-0027).
///
/// **A label chip's box, filled.** Its outline is drawn in the fill's own
/// colour at a label chip's width, so `NoteCardGeometry.labelChipSize`
/// predicts it as it does a label; the fill is what tells it from the
/// outlined labels beside it. Not a control, as no chip here is: a tap
/// opens the note, and the editor is where the copy is explained.
class _CopyChip extends StatelessWidget {
  const _CopyChip({required this.notice});

  final core.CardCopyNotice notice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fill = theme.colorScheme.secondaryContainer;
    return Chip(
      label: Text(NoteCardGeometry.copyNoticeWords(notice)),
      labelStyle: theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.onSecondaryContainer,
      ),
      backgroundColor: fill,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: NoteCardGeometry.labelChipDensity,
      padding: NoteCardGeometry.labelChipPadding,
      labelPadding: NoteCardGeometry.labelChipLabelPadding,
      side: BorderSide(
        color: fill,
        width: NoteCardGeometry.labelChipBorderWidth,
      ),
    );
  }
}

/// Says the note holds something to play, and nothing about how many.
///
/// One icon whatever the count, and no tap of its own: this says what is
/// on the note the way a chip says which labels are, and the note is one
/// tap away.
///
/// **On a coloured note it wears the note's control surface**, as a
/// picture tile not drawn yet does beside it ([AttachmentTile.surface]):
/// ADR-0033's one rung over the note's colour, where a grey of the
/// scheme's own would be a disc set into the colour. Its glyph is then
/// `onSurface`, the pair the palette's contrast test holds at 4.5:1.
class _PlayIcon extends StatelessWidget {
  const _PlayIcon({required this.surface});

  /// The card's control surface; null on Default, where the circle is
  /// the scheme's `surfaceContainerHighest` and the glyph
  /// `onSurfaceVariant`.
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    final surface = this.surface;
    return SizedBox.square(
      dimension: NoteCardGeometry.playIconSize,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: surface ?? colours.surfaceContainerHighest,
        ),
        child: Icon(
          Icons.play_arrow,
          size: NoteCardGeometry.playIconSize / 2,
          color: surface == null ? colours.onSurfaceVariant : colours.onSurface,
          semanticLabel: 'This note holds something to play',
        ),
      ),
    );
  }
}

/// One entry of the strip: a label's name, or the count of the ones
/// there was no room for.
class _LabelChip extends StatelessWidget {
  const _LabelChip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Chip(
      label: Text(text),
      // A card's chip names a label; it is not a control, and nothing
      // taps it. Material's 48-pixel tap target and its full-size label
      // are for chips that do something, and here they cost ten pixels a
      // row in a card that has three rows to spend.
      labelStyle: Theme.of(context).textTheme.labelMedium,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: NoteCardGeometry.labelChipDensity,
      padding: NoteCardGeometry.labelChipPadding,
      labelPadding: NoteCardGeometry.labelChipLabelPadding,
      // The same outline Material would have drawn, named here so that
      // `NoteCardGeometry.labelChipSize` can count the pixels it costs.
      side: BorderSide(
        color: Theme.of(context).colorScheme.outline,
        width: NoteCardGeometry.labelChipBorderWidth,
      ),
    );
  }
}
