import 'dart:convert';

import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../domain/held_note_version.dart';

/// The `held_note_versions` table: versions waiting for an editor to close
/// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
///
/// Rows and queries only. *When* a version is held, and what happens when it
/// is released, are [NoteService]'s.
class HeldNoteVersionRepository {
  HeldNoteVersionRepository(this._db);

  final AppDatabase _db;

  /// Holds [contentJson] for [noteId], replacing anything already held.
  ///
  /// [supersedes] is written only by the first hold. A later version —
  /// arriving during the same session, or after it while the hold waits for
  /// its release — replaces what is held but not what the local text forked
  /// off, which has not changed.
  ///
  /// A read and then a write, so the caller runs it inside the transaction
  /// that decided to hold.
  Future<void> hold(
    String noteId, {
    required String contentJson,
    required String? supersedes,
  }) async {
    final held = await heldFor(noteId);
    await _db
        .into(_db.heldNoteVersions)
        .insertOnConflictUpdate(
          HeldNoteVersionsCompanion.insert(
            noteId: noteId,
            contentJson: contentJson,
            supersedes: Value(held == null ? supersedes : held.supersedes),
          ),
        );
  }

  Future<HeldNoteVersion?> heldFor(String noteId) async {
    final row = await (_db.select(
      _db.heldNoteVersions,
    )..where((t) => t.noteId.equals(noteId))).getSingleOrNull();
    return row == null ? null : _toHeldVersion(row);
  }

  /// Every note holding a version, for the launch that has to release what a
  /// process that ended never got to.
  Future<List<HeldNoteVersion>> all() async {
    final rows = await _db.select(_db.heldNoteVersions).get();
    return rows.map(_toHeldVersion).toList(growable: false);
  }

  Future<void> release(String noteId) async {
    await (_db.delete(
      _db.heldNoteVersions,
    )..where((t) => t.noteId.equals(noteId))).go();
  }

  HeldNoteVersion _toHeldVersion(HeldNoteVersionRow row) => HeldNoteVersion(
    noteId: row.noteId,
    payload: jsonDecode(row.contentJson) as Map<String, Object?>,
    supersedes: row.supersedes,
  );
}
