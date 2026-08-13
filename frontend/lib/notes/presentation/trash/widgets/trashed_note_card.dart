import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../domain/document_text_preview.dart';
import '../../../domain/note.dart';
import '../../../domain/note_service.dart';

/// A trashed note's card: what it says, and the only two things left to do
/// with it.
///
/// Not `NoteCard` with its actions swapped. A card in the trash carries
/// neither pin nor archive -- both are edits, and a note here is not being
/// edited -- and it carries no label chips: a note in a holding pen is being
/// recognised, not filed. What the two share is the preview, which is the
/// same question asked of the same document.
class TrashedNoteCard extends StatelessWidget {
  const TrashedNoteCard({
    super.key,
    required this.note,
    required this.onTap,
    required this.onRestore,
    required this.onDeleteForever,
  });

  final Note note;

  /// Opens the note read-only. Tapping a trashed note in Keep opens it; it
  /// simply refuses the edit.
  final VoidCallback onTap;

  final VoidCallback onRestore;
  final VoidCallback onDeleteForever;

  @override
  Widget build(BuildContext context) {
    final notes = context.read<NoteService>();
    return Card(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                note.title.isEmpty ? 'Untitled note' : note.title,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Expanded(
                child: FutureBuilder<String?>(
                  future: notes.loadDocumentJson(note.id),
                  builder: (context, snapshot) => Text(
                    _previewOf(snapshot.data),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Restore',
                    icon: const Icon(Icons.restore_from_trash_outlined),
                    onPressed: onRestore,
                  ),
                  IconButton(
                    tooltip: 'Delete forever',
                    icon: const Icon(Icons.delete_forever_outlined),
                    onPressed: onDeleteForever,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The document as its first few lines, or nothing at all for a note whose
  /// content this device has never loaded.
  String _previewOf(String? documentJson) {
    if (documentJson == null) return '';
    final decoded = jsonDecode(documentJson) as Map<String, Object?>;
    return documentPlainTextPreview(
      Document.fromJson(Map<String, Object>.from(decoded)),
    );
  }
}
