import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import '../../database/app_database.dart';
import '../domain/document_preview.dart';
import '../domain/note_preview.dart';

/// The `documents` table: one row of rich content per note.
///
/// Rows only. When a document is owed to the account is [NoteService]'s --
/// the two domains stay separate locally but travel as one record
/// (`doc/adr/0011-one-snapshot-per-note.md`).
class DocumentRepository {
  DocumentRepository(this._db, {Logger? logger})
    : _logger = logger ?? Logger('DocumentRepository');

  final AppDatabase _db;
  final Logger _logger;

  Future<String?> loadDocumentJson(String noteId) async {
    final row = await (_db.select(
      _db.documents,
    )..where((t) => t.noteId.equals(noteId))).getSingleOrNull();
    return row?.contentJson;
  }

  /// The document as the record carries it, or null for a note nobody has
  /// opened.
  ///
  /// Decoded here rather than by the caller: this is the only place that
  /// knows the column holds AppFlowy's `Document.toJson()` as text, which is
  /// also where it is encoded on the way in.
  Future<Map<String, Object?>?> loadDocument(String noteId) async {
    final contentJson = await loadDocumentJson(noteId);
    if (contentJson == null) return null;
    return (jsonDecode(contentJson) as Map).cast<String, Object?>();
  }

  /// Drops the note's content.
  Future<void> forget(String noteId) async {
    await (_db.delete(
      _db.documents,
    )..where((t) => t.noteId.equals(noteId))).go();
  }

  /// Overwrites the note's document, and the preview derived from it.
  ///
  /// [updatedAt] is the caller's rather than `now`, because a document
  /// arriving from another device carries the time of the edit that made it,
  /// not the time it landed here.
  ///
  /// The preview is computed here because this is the only place content is
  /// written -- a local edit and a remote apply both arrive through it -- so
  /// there is no path that can change the document and leave the preview
  /// behind. Reading it back costs a column instead of a parse per card
  /// (`frontend/doc/architecture/persistence.md`).
  ///
  Future<void> store({
    required String noteId,
    required Map<String, Object?> documentJson,
    required DateTime updatedAt,
  }) async {
    final preview = _previewOf(noteId, documentJson);
    await _db
        .into(_db.documents)
        .insertOnConflictUpdate(
          DocumentsCompanion.insert(
            noteId: noteId,
            contentJson: jsonEncode(documentJson),
            preview: Value(preview.stored),
            updatedAt: updatedAt,
          ),
        );
  }

  /// What a card draws for the document, or nothing when it cannot be read
  /// as a document at all.
  ///
  /// **Content is stored either way.** The blob is the note; the preview is a
  /// convenience derived from it. Refusing the write would turn the one
  /// content write path into a validator, and would fail a remote apply as a
  /// device fault rather than as an unreadable record -- which is neither
  /// what the intake does with content it cannot parse
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`) nor something
  /// this layer is in a position to decide.
  ///
  /// Reported rather than swallowed: a document that will not parse here will
  /// not open in the editor either, and the log is where that first shows up.
  NotePreview _previewOf(String noteId, Map<String, Object?> documentJson) {
    try {
      final json = Map<String, Object>.from(documentJson);
      final document = Document.fromJson(json);
      return notePreviewOf(document);
    } on Object catch (error, stackTrace) {
      _logger.warning(
        'Note $noteId stored a document no preview could be read from',
        error,
        stackTrace,
      );
      return NotePreview.empty;
    }
  }
}
