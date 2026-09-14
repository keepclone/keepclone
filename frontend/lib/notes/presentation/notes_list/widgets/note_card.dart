import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/note_palette.dart';
import '../../../domain/label_entry.dart';
import '../../../domain/label_index.dart';
import '../../../domain/note_list_item.dart';
import '../../../domain/note_preview.dart';
import '../../../../sync/domain/blob_service.dart';
import '../../attachments/attachment_grid_plan.dart';
import '../../attachments/attachment_grid_view.dart';
import '../../attachments/attachment_watch.dart';
import '../../attachments/blob_image.dart';
import '../../preview/note_preview_plan.dart';
import '../../preview/note_preview_view.dart';

/// Every number a card's height is made of, and the two rules that bound the
/// parts of it that are text.
///
/// **The card is described twice** — once by the widgets below, once by
/// `layout/note_card_metrics.dart`, which has to know how tall a card will be
/// before the card exists. The list's layout is wrong the moment the two
/// descriptions disagree, and the symptom is cards overlapping on screen. A
/// constant that exists once cannot disagree with itself, so every number
/// either side needs lives here and neither side writes its own.
///
/// **The preview is the exception, and is described once.** It is a
/// `NotePreviewPlan`, worked out by the metric and handed to the card, so the
/// rows the list packed and the rows the card drew are the same rows
/// (`../../preview/note_preview_plan.dart`). What is left here for it is
/// [previewBounds] — how much of one this card has room for.
abstract final class NoteCardGeometry {
  /// The [Card]'s own margin, set on the widget rather than left to
  /// `CardTheme`, so that theming the app cannot move the list underneath
  /// its own prediction.
  static const margin = EdgeInsets.all(4);

  static const padding = EdgeInsets.all(12);

  /// Between the title row and the preview.
  static const titleGap = 4.0;

  /// Between the preview and the label strip. There only when there is a
  /// strip -- which is labels, or something on the note to play.
  static const labelStripGap = 8.0;

  /// Between the collage and the title row. There only when the card draws a
  /// collage, because the grid is.
  static const attachmentGridGap = 8.0;

  /// How many rows of a note's collage this card draws, and therefore how
  /// many pictures fit on one: three to a row, so six.
  ///
  /// The card's own bound and not the collage's: the editor passes none and
  /// draws every row (`../../attachments/attachment_grid_plan.dart`). What is
  /// past it is drawn nowhere and said nothing about -- no "+n", which is
  /// Keep's own answer.
  static const attachmentGridRows = 2;

  /// The round play icon's box, which is the strip's leading entry on a note
  /// holding something that is not a picture.
  ///
  /// Under a chip's height at every text scale, so it never sets the height
  /// of a run it shares with one. It does not grow with the system font
  /// scale, for the reason [markerSize] does not: [Icon] leaves
  /// `applyTextScaling` off.
  static const playIconSize = 24.0;

  /// The attention marker's icon, and the gap between it and the title. It
  /// does not grow with the system font scale: [Icon] leaves
  /// `applyTextScaling` off, so this is 18 pixels at every scale.
  static const markerSize = 18.0;
  static const markerGap = 4.0;

  /// How much of a note's preview this card has room for: ten wrapped lines
  /// of a text note, or ten items of a checklist, each wrapping to three.
  ///
  /// The numbers are the domain's, because the write applies them too — a
  /// line past them is stored nowhere and can never be reached
  /// (`notes/domain/note_preview.dart`). What is decided here is that this
  /// card spends the whole of them and draws the two rows past the items.
  ///
  /// The title has no such bound. It wraps for as many lines as it takes and
  /// never fades out, which is what Keep does and what makes a long-titled
  /// note a tall card.
  static const previewBounds = NotePreviewBounds(
    maxLines: previewMaxLines,
    maxItemLines: previewItemMaxLines,
    showsExtras: true,
  );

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
    // A note with no labels is most notes, and this runs per card on every
    // recompute: the constant costs no allocation at all.
    if (labels.isEmpty) return const [];
    if (labels.length <= maxLabelEntries) {
      return [for (final label in labels) label.name];
    }
    final shown = labels.take(maxLabelEntries - 1);
    final hidden = labels.length - maxLabelEntries + 1;
    return [for (final label in shown) label.name, 'and $hidden more'];
  }
}

/// A note's card in the list: the pictures it holds, a title, the note's own
/// text as the editor renders it, and up to three of its labels.
///
/// **That is everything it shows.** It offers no way to pin or archive the
/// note, and says nothing about either state: both are the editor's, one tap
/// away, or the selection bar's over several notes at once, and a card that
/// carried them was mostly buttons. Keep's cards carry neither control
/// either. What says a note is pinned is the section it sits in.
///
/// Everything it draws comes from the one [NoteListItem] it is handed and the
/// [preview] plan measured for it, and it reads nothing else: the preview was
/// derived when the document was written and travels with the note out of the
/// list query (`frontend/doc/architecture/editor.md`). That is what makes a
/// card's height knowable before it is built, which is what the list's layout
/// needs.
///
/// **It is handed its plan rather than working one out.** Measuring in
/// `build()` would be a second description of the preview and a second set of
/// `TextPainter`s per card; the metric that said how tall this card would be
/// already has the answer (`layout/note_card_metrics.dart`).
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
    required this.preview,
    required this.labelIndex,
    required this.onTap,
    this.attachments = AttachmentGridPlan.empty,
    this.blobService,
    this.attachmentWatch,
    this.onLongPress,
    this.onPressMove,
    this.onPressEnd,
    this.selected = false,
    this.attentionMessage,
    this.copyMessage,
    this.onReviewCopy,
    this.waitingMessage,
  });

  final NoteListItem item;

  /// What this card draws for the note's text, already measured at this
  /// card's own width, scale and theme.
  final NotePreviewPlan preview;

  /// The collage this card draws above the title, already packed at this
  /// card's own width and bounded at [NoteCardGeometry.attachmentGridRows].
  ///
  /// Handed over rather than worked out here, for the reason [preview] is:
  /// the metric that said how tall this card would be already packed it, and
  /// a card that packed its own would be a second description of the collage
  /// (`layout/note_card_metrics.dart`).
  ///
  /// Defaulted to the empty plan, which is what a note holding nothing draws
  /// and what the surfaces that show a card without a list behind them pass.
  final AttachmentGridPlan attachments;

  /// The account's attachment pipeline, asked at the moment a tile loads, or
  /// null where there is nothing to ask.
  ///
  /// A closure rather than the service, because it belongs to one session and
  /// is rebuilt when that changes: a card holding one would go on asking the
  /// previous account's keys for bytes
  /// (`../../attachments/blob_image.dart`). Null draws every tile as a
  /// picture that has not arrived, which is what it is.
  final BlobService? Function()? blobService;

  /// What the collage's tiles watch about their blobs -- the mark while a
  /// picture is not on the server, a fresh load when its bytes arrive -- or
  /// null where they watch nothing. Neither changes a tile's box.
  final AttachmentWatch? attachmentWatch;

  /// What is outstanding about this note's record, or null when nothing is.
  ///
  /// A plain sentence rather than sync's own value: whether a record is
  /// held is sync's to decide, and a card is not the place notes'
  /// presentation starts importing that. Whoever builds the card resolves
  /// it (`sync/presentation/record_attention_text.dart`).
  final String? attentionMessage;

  /// What this note is waiting to have reviewed, or null when it is not a
  /// side of an unresolved conflict.
  ///
  /// A plain sentence for [attentionMessage]'s reason: which of the two kinds
  /// of copy this is, and whether there is still a counterpart, is the notes
  /// domain's question and is answered before a card is built
  /// (`notes/presentation/conflict_review/note_copy_text.dart`).
  ///
  /// **The sync marker wins where a note has both.** A record the account
  /// cannot take is the more urgent thing, and a card has one marker slot:
  /// two would break `layout/note_card_metrics.dart`'s height prediction, and
  /// cards would overlap.
  final String? copyMessage;

  /// Opening the review from the marker. The rest of the card still opens the
  /// editor, which is what a card is for.
  final VoidCallback? onReviewCopy;

  /// Why an edit of this note has not gone out while nothing is wrong with
  /// it, or null: the account is full and the edit waits for room.
  ///
  /// A plain sentence for [attentionMessage]'s reason. **The quietest of the
  /// three and the last to claim the slot**: a held record or an unreviewed
  /// copy says something about this note, where this says something about
  /// the account that the sync icon already says louder.
  final String? waitingMessage;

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
    final marker = _marker;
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
                  if (attachments.rows.isNotEmpty) ...[
                    AttachmentGridView(
                      plan: attachments,
                      imageFor: _imageFor,
                      watch: attachmentWatch,
                    ),
                    const SizedBox(height: NoteCardGeometry.attachmentGridGap),
                  ],
                  Row(
                    // The marker sits beside the title's first line rather
                    // than in the middle of it: a title of six lines centres
                    // nothing useful.
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (marker != null) ...[
                        marker,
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
                  NotePreviewView(plan: preview),
                  if (labels.isNotEmpty ||
                      attachments.holdsSomethingToPlay) ...[
                    const SizedBox(height: NoteCardGeometry.labelStripGap),
                    _LabelStrip(
                      labels: labels,
                      plays: attachments.holdsSomethingToPlay,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Where the tile at [index] gets its bytes.
  ///
  /// One provider per blob address, so Flutter's own `ImageCache` serves this
  /// card, the editor and the viewer from one decode.
  ImageProvider<Object> _imageFor(int index) {
    final service = blobService;
    return BlobImage(
      attachments.tiles[index].attachment.ciphertextHash,
      blobService: service ?? _nothingIsSignedIn,
    );
  }

  /// The one marker this card may wear, or nothing.
  ///
  /// Sync first, deliberately: a record the account will not take is worse
  /// news than a copy waiting to be looked at, and there is room for one. An
  /// edit waiting for room on the account comes last, because nothing about
  /// this note is wrong.
  Widget? get _marker {
    final message = attentionMessage;
    if (message != null) return _AttentionMarker(message: message);
    final copy = copyMessage;
    if (copy != null) return _CopyMarker(message: copy, onTap: onReviewCopy);
    final waiting = waitingMessage;
    if (waiting != null) return _WaitingMarker(message: waiting);
    return null;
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

/// A card built with no pipeline behind it, whose tiles are pictures that
/// have not arrived. A constant, so a card that draws none allocates none.
BlobService? _nothingIsSignedIn() => null;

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
  const _LabelStrip({required this.labels, required this.plays});

  final List<ActiveLabel> labels;

  /// Whether the note holds something the collage does not draw, which the
  /// strip leads with one play icon for.
  final bool plays;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.chipsWithoutAFill(Theme.of(context)),
      child: Wrap(
        spacing: NoteCardGeometry.labelGap,
        runSpacing: NoteCardGeometry.labelGap,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (plays) const _PlayIcon(),
          for (final entry in NoteCardGeometry.labelStripEntries(labels))
            _LabelChip(text: entry),
        ],
      ),
    );
  }
}

/// Says the note holds something to play, and nothing about how many.
///
/// **One icon whatever the count, and no tap of its own.** `F050` took the
/// controls off a card, so this says what is on the note the way a chip says
/// which labels are: the note is one tap away and playing happens there
/// (`F073`).
class _PlayIcon extends StatelessWidget {
  const _PlayIcon();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox.square(
      dimension: NoteCardGeometry.playIconSize,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: theme.colorScheme.surfaceContainerHighest,
        ),
        child: Icon(
          Icons.play_arrow,
          size: NoteCardGeometry.playIconSize / 2,
          color: theme.colorScheme.onSurfaceVariant,
          semanticLabel: 'This note holds something to play',
        ),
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
/// Says this note is one side of a conflict nobody has settled, and opens the
/// review.
///
/// **The marker is the tap target and the card is not.** A card opens its
/// note, which is what a card does everywhere else in this app; the review is
/// a different destination and gets a control of its own rather than
/// overloading the one that is already there.
///
/// It occupies [_AttentionMarker]'s slot, at the same size and gap, so the
/// list's height prediction needs to know only *that* a card is marked and
/// never which of the two it is (`layout/note_card_metrics.dart`).
class _CopyMarker extends StatelessWidget {
  const _CopyMarker({required this.message, required this.onTap});

  final String message;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      child: InkResponse(
        onTap: onTap,
        // Left at the icon's own size: a tap target grown to Material's 48
        // pixels would be taller than the row the prediction measured.
        radius: NoteCardGeometry.markerSize,
        child: Icon(
          Icons.difference_outlined,
          size: NoteCardGeometry.markerSize,
          color: Theme.of(context).colorScheme.primary,
          semanticLabel: message,
        ),
      ),
    );
  }
}

/// Says this note has an edit that has not reached the server, because the
/// account has no room for it.
///
/// **Grey, and not a control.** It is a fact about the account the note is
/// in, not a fault of the note's, and the sync icon is where the account's
/// state is said loudly and where freeing space is explained. It takes
/// [_AttentionMarker]'s slot at the same size and gap, for the reason
/// [_CopyMarker] does.
class _WaitingMarker extends StatelessWidget {
  const _WaitingMarker({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      child: Icon(
        Icons.cloud_off_outlined,
        size: NoteCardGeometry.markerSize,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        semanticLabel: message,
      ),
    );
  }
}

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
