import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/document_text_preview.dart';
import '../../../domain/label_index.dart';
import '../../../domain/note.dart';
import '../../../domain/note_service.dart';

/// A note's card in the list: title, a plain-text preview of its document
/// content, and pin/archive actions. The preview is loaded lazily per card
/// (rather than joined into the notes-list query) to keep the Note and
/// Document domains queried independently, per
/// `frontend/doc/architecture/editor.md`.
class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.note,
    required this.labelIndex,
    required this.onTap,
    required this.onTogglePinned,
    required this.onToggleArchived,
    this.attentionMessage,
  });

  final Note note;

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
  final VoidCallback onTogglePinned;
  final VoidCallback onToggleArchived;

  @override
  Widget build(BuildContext context) {
    final notes = context.read<NoteService>();
    final labels = labelIndex.activeOf(note.labelIds);
    final message = attentionMessage;
    return Card(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (message != null) ...[
                    _AttentionMarker(message: message),
                    const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: Text(
                      note.title.isEmpty ? 'Untitled note' : note.title,
                      style: Theme.of(context).textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: note.pinned ? 'Unpin' : 'Pin',
                    icon: Icon(
                      note.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    ),
                    onPressed: onTogglePinned,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              FutureBuilder<String?>(
                future: notes.loadDocumentJson(note.id),
                builder: (context, snapshot) {
                  final json = snapshot.data;
                  final preview = json == null
                      ? ''
                      : documentPlainTextPreview(
                          Document.fromJson(
                            Map<String, Object>.from(
                              jsonDecode(json) as Map<String, Object?>,
                            ),
                          ),
                        );
                  return Text(
                    preview,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium,
                  );
                },
              ),
              if (labels.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 4,
                  children: [
                    for (final label in labels)
                      Chip(
                        label: Text(label.name),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ],
              Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  tooltip: note.archived ? 'Unarchive' : 'Archive',
                  icon: Icon(
                    note.archived ? Icons.unarchive : Icons.archive_outlined,
                  ),
                  onPressed: onToggleArchived,
                ),
              ),
            ],
          ),
        ),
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
