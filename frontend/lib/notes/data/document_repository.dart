import 'dart:convert';

import '../../database/app_database.dart';

/// The `documents` table: one row of rich content per note.
///
/// Rows only. When a document is owed to the account is [NoteService]'s --
/// the two domains stay separate locally but travel as one record
/// (`doc/adr/0011-one-snapshot-per-note.md`).
class DocumentRepository {
  DocumentRepository(this._db);

  final AppDatabase _db;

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

  /// Overwrites the note's document.
  ///
  /// [updatedAt] is the caller's rather than `now`, because a document
  /// arriving from another device carries the time of the edit that made it,
  /// not the time it landed here.
  Future<void> store({
    required String noteId,
    required Map<String, Object?> documentJson,
    required DateTime updatedAt,
  }) async {
    await _db
        .into(_db.documents)
        .insertOnConflictUpdate(
          DocumentsCompanion.insert(
            noteId: noteId,
            contentJson: jsonEncode(documentJson),
            updatedAt: updatedAt,
          ),
        );
  }
}
