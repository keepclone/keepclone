import 'package:drift/drift.dart';

/// A version of a note that arrived while somebody was typing into it, kept
/// until they stop (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
///
/// **One row per note, replaced by anything newer.** A note is a whole
/// snapshot (`doc/adr/0011-one-snapshot-per-note.md`), so the newest held
/// version says everything the ones before it said. That is where this
/// differs from the quarantine ADR-0024 describes, which keeps a chain
/// because a merged kind's intermediate version can carry entries its
/// successor does not.
///
/// The payload is stored rather than a marker saying to re-fetch it. The
/// pull cursor has already moved past this version, so a hold that lived
/// only in memory would lose it outright the moment the process died; and
/// `records:fetch` answers with a record's *newest* version, which after the
/// session's own commit is this device's own text.
@DataClassName('HeldNoteVersionRow')
class HeldNoteVersions extends Table {
  TextColumn get noteId => text()();

  /// The arriving payload, exactly as it was received -- not re-encoded from
  /// a parsed snapshot, so a field this build does not understand survives
  /// the wait (`doc/adr/0026-payload-format-versioning.md`).
  TextColumn get contentJson => text()();

  /// The version this device held when the first hold began: what the two
  /// sides last agreed on, and therefore what the conflict copy names as its
  /// fork point. Kept from the first hold rather than updated by later ones,
  /// because the local text has not moved on since.
  ///
  /// Null when this device had no version of the note yet, which is a note
  /// it minted itself and has never pushed.
  TextColumn get supersedes => text().nullable()();

  @override
  Set<Column> get primaryKey => {noteId};
}
