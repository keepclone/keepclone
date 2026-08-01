import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../data/document_repository.dart';
import '../../../domain/document_text_preview.dart';
import '../../../domain/label_index.dart';
import '../../../domain/note.dart';

/// A note's card in the list: title, a plain-text preview of its document
/// content, and pin/archive actions. The preview is loaded lazily per card
/// (rather than joined into the notes-list query) to keep the Note and
/// Document domains queried independently, per architecture.md.
class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.note,
    required this.labelIndex,
    required this.onTap,
    required this.onTogglePinned,
    required this.onToggleArchived,
  });

  final Note note;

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
    final documentRepository = context.read<DocumentRepository>();
    final labels = labelIndex.activeOf(note.labelIds);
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
                future: documentRepository.loadDocumentJson(note.id),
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
