import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/label_entry.dart';
import '../../../domain/label_index.dart';
import '../../../domain/note_list_item.dart';

/// A note's card in the list: a title, a plain-text preview of its document
/// content, and up to three of its labels.
///
/// **That is everything it shows.** It offers no way to pin or archive the
/// note, and says nothing about either state: both are the editor's, one tap
/// away, and a card that carried them was mostly buttons. Keep's cards carry
/// neither control either. Pinned notes are legible through the order the
/// list is in until `F052` gives them a section of their own.
///
/// Everything it draws comes from the one [NoteListItem] it is handed, and it
/// reads nothing else: the preview was computed when the document was written
/// and travels with the note out of the list query
/// (`frontend/doc/architecture/editor.md`). That is what makes a card's
/// height knowable before it is built, which is what the list's layout needs.
///
/// **Its height is a function of what it shows, never of the box it is
/// given.** The column is a fixed set of rows — marker and title, preview,
/// label strip — each of them bounded to a known line count, and none of
/// them stretched to fill what is left. A flexible child anywhere on the
/// vertical axis would make that untrue silently, and the list's layout
/// wrong with it (`F054` computes each card's height before building it).
class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.item,
    required this.labelIndex,
    required this.onTap,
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

  @override
  Widget build(BuildContext context) {
    final note = item.note;
    final labels = labelIndex.activeOf(note.labelIds);
    final message = attentionMessage;
    return Card(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (message != null) ...[
                    _AttentionMarker(message: message),
                    const SizedBox(width: 4),
                  ],
                  // The card's one flexible child, and it divides the row's
                  // width rather than the column's height: the title is a
                  // single line whatever is left of the tile.
                  Expanded(
                    child: Text(
                      note.title.isEmpty ? 'Untitled note' : note.title,
                      style: Theme.of(context).textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                item.preview,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (labels.isNotEmpty) ...[
                const SizedBox(height: 8),
                _LabelStrip(labels: labels),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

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
class _LabelStrip extends StatelessWidget {
  const _LabelStrip({required this.labels});

  /// Three entries, each at worst on a row of its own: this is what bounds
  /// the strip's height, and with it the card's.
  static const _maxEntries = 3;

  /// One gap between two chips, whether they sit side by side or on rows of
  /// their own: a [Wrap] leaves `runSpacing` at zero unless it is told
  /// otherwise, and a wrapped row lands flush against the one above it.
  static const _gap = 4.0;

  final List<ActiveLabel> labels;

  @override
  Widget build(BuildContext context) {
    // The count takes one of the three slots when there is one to give, so
    // what is left for named labels is two rather than three.
    final namesTheRest = labels.length > _maxEntries;
    final shown = namesTheRest ? labels.take(_maxEntries - 1).toList() : labels;
    final hidden = labels.length - shown.length;
    return Wrap(
      spacing: _gap,
      runSpacing: _gap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final label in shown) _LabelChip(text: label.name),
        if (hidden > 0) _LabelChip(text: 'and $hidden more'),
      ],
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
      visualDensity: VisualDensity.compact,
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
        size: 18,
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
