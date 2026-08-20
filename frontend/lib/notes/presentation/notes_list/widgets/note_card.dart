import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/note_palette.dart';
import '../../../domain/label_entry.dart';
import '../../../domain/label_index.dart';
import '../../../domain/note_list_item.dart';

/// Every number a card's height is made of, and the two rules that bound the
/// parts of it that are text.
///
/// **The card is described twice** — once by the widgets below, once by
/// `layout/note_card_metrics.dart`, which has to know how tall a card will be
/// before the card exists. The list's layout is wrong the moment the two
/// descriptions disagree, and the symptom is cards overlapping on screen. A
/// constant that exists once cannot disagree with itself, so every number
/// either side needs lives here and neither side writes its own.
abstract final class NoteCardGeometry {
  /// The [Card]'s own margin, set on the widget rather than left to
  /// `CardTheme`, so that theming the app cannot move the list underneath
  /// its own prediction.
  static const margin = EdgeInsets.all(4);

  static const padding = EdgeInsets.all(12);

  /// Between the title row and the preview.
  static const titleGap = 4.0;

  /// Between the preview and the label strip. There only when there are
  /// labels, because the strip is.
  static const labelStripGap = 8.0;

  /// The attention marker's icon, and the gap between it and the title. It
  /// does not grow with the system font scale: [Icon] leaves
  /// `applyTextScaling` off, so this is 18 pixels at every scale.
  static const markerSize = 18.0;
  static const markerGap = 4.0;

  /// How many wrapped lines of the preview a card shows before it ellipses.
  ///
  /// The title has no such bound. It wraps for as many lines as it takes and
  /// never fades out, which is what Keep does and what makes a long-titled
  /// note a tall card.
  static const previewMaxLines = 10;

  /// Three entries, each at worst on a row of its own. This is what bounds
  /// the strip's height, and with it the card's.
  static const maxLabelEntries = 3;

  /// One gap between two chips, whether they sit side by side or on rows of
  /// their own: a [Wrap] leaves `runSpacing` at zero unless it is told
  /// otherwise, and a wrapped row lands flush against the one above it.
  static const labelGap = 4.0;

  /// A label chip's own box, set here rather than taken from Material's
  /// defaults for the same reason [margin] is: [labelChipSize] predicts this
  /// chip, and a default the app does not own would drift under it.
  static const labelChipPadding = EdgeInsets.all(8);
  static const labelChipLabelPadding = EdgeInsets.symmetric(horizontal: 8);
  static const labelChipDensity = VisualDensity.compact;

  /// The chip's outline, which costs a pixel on every side because a shape's
  /// stroke is drawn *inside* the box it is given: `Ink` pads its child by
  /// the decoration's `dimensions`, so the border is layout, not paint.
  static const labelChipBorderWidth = 1.0;

  /// Material's floor for a chip's content box, which is `_kChipHeight` and
  /// private. Mirrored here because [labelChipSize] cannot ask for it; the
  /// prediction test is what notices if a Flutter release moves it.
  static const _materialChipContentFloor = 32.0;

  /// What a [Chip] measures around a label of [labelSize], under the
  /// settings above.
  ///
  /// Material's own arithmetic: the content box is the larger of its floor
  /// and the label, the density adjustment is applied at half strength, the
  /// padding goes on next and the outline last. The width carries no density
  /// adjustment — `_RenderChip` only ever applies the vertical half of it.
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

  /// What the strip renders for [labels], in order: names, and the count of
  /// the ones there was no room for.
  ///
  /// The one description of the strip's contents. Past [maxLabelEntries]
  /// there is no room on a card, so the last entry stops being a label and
  /// becomes the count of those that are not shown.
  static List<String> labelStripEntries(List<ActiveLabel> labels) {
    if (labels.length <= maxLabelEntries) {
      return [for (final label in labels) label.name];
    }
    final shown = labels.take(maxLabelEntries - 1);
    final hidden = labels.length - maxLabelEntries + 1;
    return [for (final label in shown) label.name, 'and $hidden more'];
  }
}

/// A note's card in the list: a title, a plain-text preview of its document
/// content, and up to three of its labels.
///
/// **That is everything it shows.** It offers no way to pin or archive the
/// note, and says nothing about either state: both are the editor's, one tap
/// away, or the selection bar's over several notes at once, and a card that
/// carried them was mostly buttons. Keep's cards carry neither control
/// either. What says a note is pinned is the section it sits in.
///
/// Everything it draws comes from the one [NoteListItem] it is handed, and it
/// reads nothing else: the preview was computed when the document was written
/// and travels with the note out of the list query
/// (`frontend/doc/architecture/editor.md`). That is what makes a card's
/// height knowable before it is built, which is what the list's layout needs.
///
/// **Its height is a function of what it shows, never of the box it is
/// given.** The column is a fixed set of rows — marker and title, preview,
/// label strip — none of them stretched to fill what is left, and each of
/// them measurable from [NoteCardGeometry] and the text it holds. A flexible
/// child anywhere on the vertical axis would make that untrue silently, and
/// the list's layout wrong with it
/// (`frontend/doc/architecture/notes-list.md`).
///
/// **A colour is this card's surface and never a row of it.** That is what
/// keeps a coloured card and an uncoloured one with the same content exactly
/// as tall as each other, so nothing about colour reaches the prediction.
/// [selected] is the same promise, kept a different way: the border is drawn
/// inside the card's own bounds, so a selected card is exactly as tall as an
/// unselected one and the prediction never hears about selection at all.
class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.item,
    required this.labelIndex,
    required this.onTap,
    this.onLongPress,
    this.onPressMove,
    this.onPressEnd,
    this.selected = false,
    this.attentionMessage,
  });

  final NoteListItem item;

  /// What is outstanding about this note's record, or null when nothing is.
  ///
  /// A plain sentence rather than sync's own value: whether a record is
  /// held is sync's to decide, and a card is not the place notes'
  /// presentation starts importing that. Whoever builds the card resolves
  /// it (`sync/presentation/record_attention_text.dart`).
  final String? attentionMessage;

  /// Resolves the note's raw label ids to names, already in display order. A
  /// card shows nothing for an id that no longer names anything, which is how
  /// a trashed label disappears from every note without any note being
  /// rewritten.
  final LabelIndex labelIndex;

  final VoidCallback onTap;

  /// What a long press on this card asks for, or null where nothing does.
  ///
  /// It is the whole of this card's part in multi-select: the list decides
  /// what a press means and what a tap means while one is on
  /// (`notes_list_screen.dart`).
  final VoidCallback? onLongPress;

  /// The finger moving while the press is still held, with where this card
  /// currently is on screen.
  ///
  /// The rect is measured here because this is the only widget that has the
  /// card's render box; what it *means* -- whether the movement is past the
  /// slop, which slot the pointer is over, whether a drag has begun at all
  /// -- is the list's, exactly as [onLongPress] is
  /// (`notes_list_screen.dart`). Null wherever nothing reorders, which is
  /// how the archive, a label view and every other order end up with a
  /// working long press and no drag.
  final void Function(LongPressMoveUpdateDetails details, Rect cardGlobalRect)?
  onPressMove;

  /// The press ending, which is where a drag is dropped.
  final VoidCallback? onPressEnd;

  /// Whether this note is in the list's selection, which the card says with
  /// a border and nothing else.
  ///
  /// No checkbox and no overlay: `F050` took the controls off a card on
  /// purpose, and the count and the actions are the selection bar's.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final note = item.note;
    final labels = labelIndex.activeOf(note.labelIds);
    final message = attentionMessage;
    final theme = Theme.of(context);
    return Semantics(
      // A border is a state only a sighted user can read, and a state only
      // some users can read is not one the app has reported.
      selected: selected,
      child: GestureDetector(
        // One `LongPressGestureRecognizer` for this card, and all three of
        // these hang off it: a detector builds a single recognizer for the
        // whole `onLongPress*` family, so the drag's move and end are
        // further callbacks on the recognizer that selects rather than a
        // second one competing with it in the arena. That is why press to
        // select and hold-and-move to drag can be one gesture at all
        // (`frontend/doc/architecture/notes-list.md`).
        onLongPressStart: onLongPress == null ? null : (_) => onLongPress!(),
        onLongPressMoveUpdate: onPressMove == null
            ? null
            : (details) => _reportMove(context, details),
        onLongPressEnd: onPressEnd == null ? null : (_) => onPressEnd!(),
        child: Card(
          margin: NoteCardGeometry.margin,
          // Painted inside the card rather than padded into it: a `Material`
          // draws its shape's border within the box it was given, so
          // selecting a card moves nothing and `NoteCardMetrics` has to know
          // nothing about it. `note_card_test.dart` measures a selected card
          // against an unselected one and asserts they are the same height.
          shape: selected
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(_cornerRadius),
                  side: BorderSide(
                    color: theme.colorScheme.primary,
                    width: _borderWidth,
                  ),
                )
              : null,
          color: NotePalette.surfaceOf(
            note.colour,
            theme.colorScheme.brightness,
          ),
          // Cleared so the card paints the swatch rather than something near
          // it. `Material` blends `surfaceTintColor` in at the card's
          // elevation, and a colour that is nearly the one asked for is
          // invisible in light and enough to miss a contrast bar in dark.
          // Material 3 already defaults this to transparent; stated here
          // because the swatch is not a default this app is willing to
          // inherit.
          surfaceTintColor: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: NoteCardGeometry.padding,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    // The marker sits beside the title's first line rather
                    // than in the middle of it: a title of six lines centres
                    // nothing useful.
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (message != null) ...[
                        _AttentionMarker(message: message),
                        const SizedBox(width: NoteCardGeometry.markerGap),
                      ],
                      // The card's one flexible child, and it divides the
                      // row's width rather than the column's height: without
                      // it a `Text` in a `Row` lays out unbounded and runs
                      // off the side instead of wrapping.
                      Expanded(
                        child: Text(
                          note.title.isEmpty ? 'Untitled note' : note.title,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: NoteCardGeometry.titleGap),
                  Text(
                    item.preview,
                    maxLines: NoteCardGeometry.previewMaxLines,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (labels.isNotEmpty) ...[
                    const SizedBox(height: NoteCardGeometry.labelStripGap),
                    _LabelStrip(labels: labels),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Says where the finger is and where this card is, in one call.
  ///
  /// A card whose box is not laid out yet reports nothing: there is no rect
  /// to anchor a drag to, and the next update will have one.
  void _reportMove(BuildContext context, LongPressMoveUpdateDetails details) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    onPressMove!(details, box.localToGlobal(Offset.zero) & box.size);
  }
}

/// Material's own card radius, mirrored because a shape carrying a
/// [BorderSide] has to state its corner too and `CardTheme` leaves that to
/// the framework's defaults. Not in [NoteCardGeometry]: nothing here is a
/// number the card's height is made of.
const _cornerRadius = 12.0;

/// Wide enough to read as chosen on a coloured card, and drawn inside the
/// card either way, so it costs no layout.
const _borderWidth = 2.0;

/// The note's labels, at most three entries of them.
///
/// Past three there is no room on a card, so the third entry stops being a
/// label and becomes the count of the ones that are not shown. It is a chip
/// like the others: nothing on this strip is a control, so a chip there
/// promises nothing the labels beside it do not, and a bare line of text
/// among chips reads as a mistake rather than as the summary it is.
///
/// The budget is the card's and not [LabelIndex]'s: how many labels fit is a
/// layout constraint of this widget, while the index owns one rule about
/// presenting them — the order they come back in — and the drawer and the
/// pickers read that same list unbudgeted.
///
/// **The strip runs on [AppTheme.chipsWithoutAFill]**, because a `Chip`
/// paints an opaque `canvasColor` behind itself whatever its own
/// `backgroundColor` says — grey blobs over a coloured card. The reasoning
/// is on that member; the strip's own business is that nothing here is a
/// control, so nothing here has a fill to justify.
class _LabelStrip extends StatelessWidget {
  const _LabelStrip({required this.labels});

  final List<ActiveLabel> labels;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.chipsWithoutAFill(Theme.of(context)),
      child: Wrap(
        spacing: NoteCardGeometry.labelGap,
        runSpacing: NoteCardGeometry.labelGap,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final entry in NoteCardGeometry.labelStripEntries(labels))
            _LabelChip(text: entry),
        ],
      ),
    );
  }
}

/// One entry of the strip: a label's name, or the count of the ones there
/// was no room for.
class _LabelChip extends StatelessWidget {
  const _LabelChip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Chip(
      label: Text(text),
      // A card's chip names a label; it is not a control, and nothing taps
      // it. Material's 48-pixel tap target and its full-size label are for
      // chips that do something, and here they cost ten pixels a row in a
      // card that has three rows to spend.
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

/// Says this note's record has something outstanding, and what.
///
/// **The reason is on the marker, not only in the colour.** A state only a
/// sighted user can read is not a state the app has reported, which is why
/// the same sentence is the tooltip and the semantics label
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`, "What the user
/// sees").
class _AttentionMarker extends StatelessWidget {
  const _AttentionMarker({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      child: Icon(
        Icons.sync_problem,
        size: NoteCardGeometry.markerSize,
        // The warning token rather than `error`: a held note costs the
        // account one note, which is what its domain declares
        // (`SyncSeverity.local`). Amber is this app's seed colour, so the
        // token is explicit.
        color: StatusColors.of(context).warning,
        semanticLabel: message,
      ),
    );
  }
}
