import 'dart:collection';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/util/name_order.dart';
import '../../database/app_database.dart';
import '../domain/fork_origin.dart';
import '../domain/note.dart';
import '../domain/note_attachment.dart';
import '../domain/note_copy_cause.dart';
import '../domain/note_copy_mark.dart';
import '../domain/note_fork_edge.dart';
import '../domain/note_list_item.dart';
import '../domain/note_preview.dart';
import '../domain/note_snapshot.dart';
import '../domain/note_sort_direction.dart';
import '../domain/note_sort_order.dart';

/// The `notes` table and the note-to-label and note-to-blob relations.
///
/// Rows and queries only. When a note is owed to the account, and what a
/// toggle means, are [NoteService]'s
/// (`doc/adr/0022-features-are-modules.md`).
class NoteRepository {
  NoteRepository(this._db);

  final AppDatabase _db;

  /// The notes list, ordered as the UI is showing it, carrying everything a
  /// card renders.
  ///
  /// Items rather than notes, because a card also shows the document's
  /// preview and nothing outside this query should have to go and read it:
  /// a card that builds from one value is a card whose height is known
  /// before it is built (`frontend/doc/architecture/editor.md`).
  ///
  /// An omitted [direction] is [NoteSortOrder.naturalDirection] -- the way
  /// that order ran before there was a choice. Null rather than a constant
  /// default, because there is no one direction that is natural for all
  /// three: `descending` would quietly turn an unqualified title order into
  /// Z to A.
  ///
  /// Label filtering is deliberately **not** here: a note references raw
  /// label ids, and deciding whether one of them means the label being
  /// filtered on needs the label set to resolve aliases against. That join
  /// happens where both are available, over `LabelIndex.carriesLabel`.
  Stream<List<NoteListItem>> watchNotes({
    required bool archived,
    NoteSortOrder order = NoteSortOrder.lastEdited,
    NoteSortDirection? direction,
  }) {
    return _withLabelsAndPreview(
      _db.select(_db.notes)
        ..where((t) => t.archived.equals(archived) & t.trashedAt.isNull())
        ..orderBy([
          // Pinned first always, in every direction: pinning exists to
          // override the ordering, not to participate in it.
          (t) => OrderingTerm.desc(t.pinned),
          ..._termsFor(order, direction ?? order.naturalDirection),
        ]),
    ).watch().map(_groupByListItem);
  }

  /// The trash, newest first, without the notes the user is already finished
  /// with, carrying everything its card renders.
  ///
  /// Items rather than notes for the reason [watchNotes] returns them: a
  /// trashed note's card shows the document's preview too, and a card that
  /// builds from one value builds synchronously.
  ///
  /// A note whose purge has been requested is gone as far as the user is
  /// concerned; its row only survives until the delete reaches the account
  /// (`note_purge_requests_table.dart`). Excluding it with a subquery rather
  /// than in Dart keeps this one watched query: drift re-runs it when either
  /// table changes, so requesting a purge empties the card out of the trash
  /// with nothing having to say so.
  ///
  /// `id` closes the order for the reason it closes every order on the list:
  /// `trashAll` stamps one `updatedAt` across a whole selection, so a batch
  /// delete lands a run of cards this column cannot tell apart, and a re-run
  /// of the query would otherwise be free to shuffle it.
  Stream<List<NoteListItem>> watchTrash() {
    return _withLabelsAndPreview(
      _db.select(_db.notes)
        ..where(
          (t) => t.trashedAt.isNotNull() & t.id.isNotInQuery(_purgeRequested()),
        )
        ..orderBy([
          (t) => OrderingTerm.desc(t.updatedAt),
          (t) => OrderingTerm.asc(t.id),
        ]),
    ).watch().map(_groupByListItem);
  }

  Future<Note?> getNote(String id) async {
    final rows = await _selectNote(id).get();
    return _onlyNote(rows);
  }

  /// One note as a card renders it, or null when the row is gone.
  ///
  /// The same read model the two lists are built from, for the one surface
  /// that shows two notes and no list: the conflict review
  /// (`presentation/conflict_review/`). It reads the preview rather than the
  /// document, which is the whole of the comparison — there is no diff and no
  /// rich-text side by side (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// A read rather than a watch: what changes under this screen is whether
  /// the conflict is still open, and that is `watchCopyMarks`.
  Future<NoteListItem?> listItem(String id) async {
    final notes = _db.select(_db.notes)..where((t) => t.id.equals(id));
    final items = _groupByListItem(await _withLabelsAndPreview(notes).get());
    return items.isEmpty ? null : items.single;
  }

  /// The note as it stands, and again every time it changes -- including
  /// when a label comes or goes, since the join reads that table too.
  ///
  /// Null once the row is gone: a purge, or an id this device never had.
  ///
  /// **Deduplicated, deliberately.** Drift re-runs a watched query on any
  /// write to the tables it reads and emits the result without comparing it,
  /// so editing one note would otherwise wake every watcher of every other.
  /// [Note] is `@freezed` and compares by value, which is what makes
  /// `distinct` mean "this note changed" here.
  Stream<Note?> watchNote(String id) =>
      _selectNote(id).watch().map(_onlyNote).distinct();

  /// The note as the record it becomes, or null when the row is gone.
  ///
  /// [document] is handed in rather than read here, because the content is
  /// another repository's rows -- the two domains stay apart locally and
  /// travel as one record (`doc/adr/0011-one-snapshot-per-note.md`), and
  /// [NoteService] owns that joining.
  Future<NoteSnapshot?> snapshot(
    String noteId, {
    required Map<String, Object?>? document,
  }) async {
    final note = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(noteId))).getSingleOrNull();
    if (note == null) return null;

    // Sorted, so a note whose labels did not change encodes byte for byte
    // the same on every device. An unordered set would otherwise show up as
    // an edit nobody made in a history diff.
    final labels =
        await (_db.select(_db.noteLabels)
              ..where((t) => t.noteId.equals(noteId))
              ..orderBy([(t) => OrderingTerm.asc(t.labelId)]))
            .get();

    return NoteSnapshot(
      title: note.title,
      pinned: note.pinned,
      archived: note.archived,
      labelIds: labels.map((row) => row.labelId).toList(growable: false),
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      colour: note.colour,
      rank: note.rank,
      attachments: await attachmentsOf(noteId),
      trashedAt: note.trashedAt,
      forkedFrom: _forkOriginOf(note),
      copyCause: NoteCopyCause.fromWire(note.copyCause),
      document: document,
    );
  }

  /// The blobs a note holds, in the note's own order.
  ///
  /// Ordered by `position` rather than by address, unlike the label set
  /// above: this order is the user's and the grid draws it, so sorting for
  /// byte-stability here would silently rearrange somebody's photographs.
  Future<List<NoteAttachment>> attachmentsOf(String noteId) =>
      _selectAttachments(noteId).get().then(_toAttachments);

  /// The blobs a note holds, and again every time that set changes.
  ///
  /// What an open editor draws its grid from. A watch rather than a read
  /// because removing one in the viewer has to empty the grid underneath it,
  /// and because a version arriving from the account replaces the whole set
  /// (`data/note_repository.dart`'s `_replaceAttachments`).
  ///
  /// **Deduplicated, for the reason [watchNote] is.** Drift re-runs a watched
  /// query on any write to the tables it reads and emits without comparing,
  /// so attaching a blob to one note would otherwise wake the editor open on
  /// every other. [NoteAttachment] is a value, which is what makes `distinct`
  /// mean "this note's blobs changed" here.
  Stream<List<NoteAttachment>> watchAttachments(String noteId) =>
      _selectAttachments(
        noteId,
      ).watch().map(_toAttachments).distinct(_sameAttachments);

  /// One note's attachment rows, in the note's own order. Shared by the read
  /// and the watch so the two cannot answer differently.
  SimpleSelectStatement<$NoteAttachmentsTable, NoteAttachmentRow>
  _selectAttachments(String noteId) => _db.select(_db.noteAttachments)
    ..where((t) => t.noteId.equals(noteId))
    ..orderBy([(t) => OrderingTerm.asc(t.position)]);

  List<NoteAttachment> _toAttachments(List<NoteAttachmentRow> rows) => [
    for (final row in rows) _toAttachment(row),
  ];

  NoteAttachment _toAttachment(NoteAttachmentRow row) => NoteAttachment(
    ciphertextHash: row.ciphertextHash,
    mime: row.mime,
    width: row.width,
    height: row.height,
  );

  /// Whether two emissions describe the same blobs in the same order.
  ///
  /// A list of values, so `==` on the list itself is identity and would let
  /// every emission through.
  static bool _sameAttachments(
    List<NoteAttachment> before,
    List<NoteAttachment> after,
  ) {
    if (before.length != after.length) return false;
    for (var index = 0; index < before.length; index++) {
      if (before[index] != after[index]) return false;
    }
    return true;
  }

  /// Which of [ciphertextHashes] some note on this device names, trashed
  /// notes included.
  ///
  /// What decides whether a picture that came off a note is deleted or moved:
  /// an address another note names at the end of the write went to that
  /// note (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5). A
  /// query over the index `note_attachments` already carries on the hash,
  /// and asked inside the transaction that dropped the entries, so it sees
  /// what that transaction wrote.
  ///
  /// **A trashed note counts**, because it is restorable and its picture has
  /// to come back with it.
  ///
  /// **Asked [_addressesPerQuery] at a time.** Each address is a bound
  /// variable, and the SQLite this app ships binds at most 32766 to one
  /// statement. A delete asks about a handful, but the transfer pass's free
  /// asks about every confirmed blob on the device, which on a large account
  /// is more than that, and one statement would fail on a phone while it
  /// passed against the system SQLite `flutter test` loads.
  ///
  /// An empty argument asks nothing and reads nothing.
  Future<Set<String>> namedAmong(Iterable<String> ciphertextHashes) async {
    final asked = ciphertextHashes.toSet().toList(growable: false);
    final named = <String>{};
    for (var start = 0; start < asked.length; start += _addressesPerQuery) {
      final end = math.min(start + _addressesPerQuery, asked.length);
      named.addAll(await _namedIn(asked.sublist(start, end)));
    }
    return named;
  }

  /// How many addresses [namedAmong] binds to one statement: well inside the
  /// 32766 a standard SQLite build allows, with room for a statement that
  /// gains a variable, and few enough statements for tens of thousands of
  /// addresses.
  static const int _addressesPerQuery = 10000;

  /// Which note on this device names each of [ciphertextHashes], trashed
  /// notes included, as the addresses each note names among them.
  ///
  /// Exact, because an attachment belongs to one note
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`). Asked
  /// [_addressesPerQuery] at a time, for the reason [namedAmong] is.
  Future<Map<String, Set<String>>> notesNamingAmong(
    Iterable<String> ciphertextHashes,
  ) async {
    final asked = ciphertextHashes.toSet().toList(growable: false);
    final byNote = <String, Set<String>>{};
    for (var start = 0; start < asked.length; start += _addressesPerQuery) {
      final end = math.min(start + _addressesPerQuery, asked.length);
      for (final row in await _entriesNaming(asked.sublist(start, end))) {
        byNote.putIfAbsent(row.noteId, () => {}).add(row.ciphertextHash);
      }
    }
    return byNote;
  }

  Future<List<({String noteId, String ciphertextHash})>> _entriesNaming(
    List<String> asked,
  ) async {
    final attachments = _db.noteAttachments;
    final rows =
        await (_db.selectOnly(attachments)
              ..addColumns([attachments.noteId, attachments.ciphertextHash])
              ..where(attachments.ciphertextHash.isIn(asked)))
            .get();
    return [
      for (final row in rows)
        (
          noteId: row.read(attachments.noteId)!,
          ciphertextHash: row.read(attachments.ciphertextHash)!,
        ),
    ];
  }

  Future<Set<String>> _namedIn(List<String> asked) async {
    final hash = _db.noteAttachments.ciphertextHash;
    final rows =
        await (_db.selectOnly(_db.noteAttachments, distinct: true)
              ..addColumns([hash])
              ..where(hash.isIn(asked)))
            .get();
    return {
      for (final row in rows)
        if (row.read(hash) case final String named) named,
    };
  }

  /// Every blob some note on this device names, with the note naming it: the
  /// most recently updated note's first, and each note's in its own order.
  ///
  /// Trashed notes are included, for the reason [namedAmong] gives. One row
  /// per entry: an address two notes name, which only a bug leaves behind,
  /// comes back twice. Closes on the note id, so two notes updated in the
  /// same instant still come back in one order.
  Future<List<({String noteId, String ciphertextHash})>>
  attachmentsNewestFirst() async {
    final attachments = _db.noteAttachments;
    final rows =
        await (_db.selectOnly(attachments).join([
                innerJoin(
                  _db.notes,
                  _db.notes.id.equalsExp(attachments.noteId),
                ),
              ])
              ..addColumns([attachments.noteId, attachments.ciphertextHash])
              ..orderBy([
                OrderingTerm.desc(_db.notes.updatedAt),
                OrderingTerm.asc(attachments.noteId),
                OrderingTerm.asc(attachments.position),
              ]))
            .get();
    return [
      for (final row in rows)
        (
          noteId: row.read(attachments.noteId)!,
          ciphertextHash: row.read(attachments.ciphertextHash)!,
        ),
    ];
  }

  /// How many blobs a note holds.
  ///
  /// A count rather than [attachmentsOf], because the one caller only asks
  /// whether the note is empty and a note with photographs in it should not
  /// have to build them to answer.
  Future<int> attachmentCount(String noteId) async {
    final count = _db.noteAttachments.position.count();
    return (_db.selectOnly(_db.noteAttachments)
          ..addColumns([count])
          ..where(_db.noteAttachments.noteId.equals(noteId)))
        .map((row) => row.read(count) ?? 0)
        .getSingle();
  }

  /// Appends [attachment] to what the note holds, and says whether that was
  /// news.
  ///
  /// **One entry per address.** The list is the user's order rather than a
  /// set, but a second entry naming a blob the note already holds would draw
  /// the same picture twice and leave [removeAttachment] with no way to say
  /// which of the two it meant. Naming an address the note already names is
  /// therefore a no-op; the same picture attached again arrives sealed anew,
  /// at an address of its own.
  Future<bool> addAttachment(String noteId, NoteAttachment attachment) async {
    final held = await attachmentsOf(noteId);
    final already = held.any(
      (each) => each.ciphertextHash == attachment.ciphertextHash,
    );
    if (already) return false;
    await _db
        .into(_db.noteAttachments)
        .insert(_attachmentRow(noteId, held.length, attachment));
    return true;
  }

  /// Drops the entry naming [ciphertextHash], and says whether there was one.
  ///
  /// Rows only. Whether the blob is deleted with it is [NoteService]'s to
  /// decide, since only the act that dropped it knows whether it moved
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
  Future<bool> removeAttachment(String noteId, String ciphertextHash) async {
    final held = await attachmentsOf(noteId);
    final kept = [
      for (final each in held)
        if (each.ciphertextHash != ciphertextHash) each,
    ];
    if (kept.length == held.length) return false;
    // Rewritten rather than deleted in place, so `position` stays dense:
    // the column is the note's order, and the next append takes the end of
    // it by counting.
    await _replaceAttachments(noteId, kept);
    return true;
  }

  /// The pair of columns as the one thing they describe, or null when the
  /// note never forked. Half a pair is not representable: both are written
  /// together and cleared together.
  ForkOrigin? _forkOriginOf(NoteRow note) {
    final recordId = note.forkedFromRecordId;
    final changeId = note.forkedFromChangeId;
    if (recordId == null || changeId == null) return null;
    return ForkOrigin(recordId: recordId, changeId: changeId);
  }

  /// Every unreviewed copy in the account, and the two notes each one marks.
  ///
  /// Keyed by note id, so a card asks one map rather than the database: both
  /// the copy and the note it forked off map to the *same* mark, which is
  /// what makes the review reachable from either side and identical from
  /// both.
  ///
  /// **A left self-join, because the mark is a fact about two rows.** A copy
  /// is marked while its cause is set; the note it forked off is marked while
  /// that copy is live, and only for a conflict — a
  /// [NoteCopyCause.deletedElsewhere] copy forked off a record that was
  /// purged, so there is no second side and the join finds nothing. Reading
  /// the two halves as separate queries would let a card show a marker for a
  /// counterpart another query had already seen trashed.
  ///
  /// Trashed copies are left out entirely: keep-one *is* trashing the copy,
  /// so a mark that survived it would outlive the decision it stands for, and
  /// the restore is what brings both marks back.
  ///
  /// Ordered by the copy's id so that an original with more than one copy
  /// against it — three devices, one note, one gap — resolves them in a
  /// stable order rather than whichever the query happened to return first.
  Stream<Map<String, NoteCopyMark>> watchCopyMarks() {
    final original = _db.alias(_db.notes, 'original');
    final query =
        _db.select(_db.notes).join([
            leftOuterJoin(
              original,
              original.id.equalsExp(_db.notes.forkedFromRecordId),
            ),
          ])
          ..where(
            _db.notes.copyCause.isNotNull() & _db.notes.trashedAt.isNull(),
          )
          ..orderBy([OrderingTerm.asc(_db.notes.id)]);
    return query
        .watch()
        .map((rows) => _copyMarksFrom(rows, original))
        .distinct(_sameMarks);
  }

  /// Whether two readings of the marks say the same thing.
  ///
  /// Deduplicated for the reason [watchNote] is: drift re-runs a watched
  /// query on any write to the tables it reads, and this one reads `notes`
  /// twice — so every title edit in the account would otherwise wake the
  /// editor and the list over a set of marks that did not move.
  static bool _sameMarks(
    Map<String, NoteCopyMark> a,
    Map<String, NoteCopyMark> b,
  ) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  /// The joined rows as the map [watchCopyMarks] hands out.
  ///
  /// The first copy naming an original wins that original's entry, so the
  /// order the query imposed is the order the marks are worked through.
  Map<String, NoteCopyMark> _copyMarksFrom(
    List<TypedResult> rows,
    $NotesTable original,
  ) {
    final marks = <String, NoteCopyMark>{};
    for (final row in rows) {
      final copy = row.readTable(_db.notes);
      final cause = NoteCopyCause.fromWire(copy.copyCause);
      // A cause this build cannot name marks nothing: there is no sentence
      // to put on the marker and no review that would know what to offer.
      if (cause == null) continue;
      final counterpart = row.readTableOrNull(original);
      final live = counterpart != null && counterpart.trashedAt == null
          ? counterpart.id
          : null;
      final mark = NoteCopyMark(
        copyId: copy.id,
        originalId: cause == NoteCopyCause.editedInTwoPlaces ? live : null,
        cause: cause,
      );
      marks[copy.id] = mark;
      final originalId = mark.originalId;
      if (originalId != null) marks.putIfAbsent(originalId, () => mark);
    }
    return marks;
  }

  /// Takes the copy marking off a note, stamps `updatedAt`, and says whether
  /// there was one to take off.
  ///
  /// What "keep both" writes, and the whole of it: the two notes stay, and
  /// the only thing that changes is that neither is waiting to be reviewed
  /// any more. `forked_from` is deliberately untouched — it is the copy's
  /// provenance and a history view still follows it
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §4).
  ///
  /// Its own method rather than a parameter on [update], for the reason
  /// [setColour] is one: a nullable parameter cannot say both "leave it
  /// alone" and "clear it", and cleared is a state somebody chooses here.
  Future<bool> clearCopyCause(String noteId) async {
    final cleared =
        await (_db.update(
          _db.notes,
        )..where((t) => t.id.equals(noteId) & t.copyCause.isNotNull())).write(
          NotesCompanion(
            copyCause: const Value(null),
            updatedAt: Value(DateTime.now()),
          ),
        );
    return cleared > 0;
  }

  /// Every note's link to the note it forked off, read once.
  ///
  /// What the questions asked before a delete are answered from. A one-shot
  /// read on purpose: a dialog that corrected itself while it was up would be
  /// answering a question other than the one the user is reading, the same
  /// stance the retention window is quoted under.
  ///
  /// Over every note, trashed included. Which of them count is
  /// `domain/fork_lineage.dart`'s rule and not this query's -- a chain runs
  /// through the trash, and a `WHERE` here would break it.
  Future<List<NoteForkEdge>> forkEdges() async =>
      _forkEdgesFrom(await _selectForkEdges().get());

  /// The same projection, watched, for the one purge nobody is asked about.
  ///
  /// Deduplicated for the reason [watchCopyMarks] is, and narrowed for the
  /// same reason it is: this query re-runs on every write to `notes`, and a
  /// title typed anywhere in the account must not rebuild the trash over a
  /// lineage that did not move.
  Stream<List<NoteForkEdge>> watchForkEdges() =>
      _selectForkEdges().watch().map(_forkEdgesFrom).distinct(_sameEdges);

  /// `id`, `forked_from_record_id` and `trashed_at`, in a stable order.
  ///
  /// Ordered because [watchForkEdges] compares two readings position by
  /// position: without an `ORDER BY` the same rows may come back in a
  /// different order, and the deduplication would pass them on as a change.
  JoinedSelectStatement<HasResultSet, dynamic> _selectForkEdges() =>
      _db.selectOnly(_db.notes)
        ..addColumns([
          _db.notes.id,
          _db.notes.forkedFromRecordId,
          _db.notes.trashedAt,
        ])
        ..orderBy([OrderingTerm.asc(_db.notes.id)]);

  /// The projected rows as the walk reads them.
  List<NoteForkEdge> _forkEdgesFrom(List<TypedResult> rows) => [
    for (final row in rows)
      NoteForkEdge(
        // The primary key, so a row that came back has one.
        id: row.read(_db.notes.id)!,
        forkedFromRecordId: row.read(_db.notes.forkedFromRecordId),
        trashed: row.read(_db.notes.trashedAt) != null,
      ),
  ];

  /// Whether two readings of the lineage say the same thing.
  static bool _sameEdges(List<NoteForkEdge> a, List<NoteForkEdge> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Notes trashed longer ago than [cutoff], which the account may now drop.
  ///
  /// Measured from `trashedAt`, which every device reads out of the same
  /// snapshot, so siblings reach the same conclusion without comparing
  /// clocks. `updatedAt` cannot serve: it means *last edited*, so a later
  /// write to a trashed row would postpone the purge, and a snapshot whose
  /// last edit predates its trashing would bring it forward
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// A live note has no stamp, and null never compares less than the cutoff,
  /// so nothing outside the trash is selected.
  Future<List<String>> trashedBefore(DateTime cutoff) async {
    final rows = await (_db.select(
      _db.notes,
    )..where((t) => t.trashedAt.isSmallerThanValue(cutoff))).get();
    return rows.map((row) => row.id).toList(growable: false);
  }

  /// The ids of every note in the trash, whatever its purge is waiting on.
  ///
  /// What emptying the trash acts on, so it deliberately includes a note
  /// already requested: asking twice writes nothing, and filtering here would
  /// only make the answer depend on a second table for no gain.
  Future<List<String>> trashedIds() async {
    final rows = await (_db.select(
      _db.notes,
    )..where((t) => t.trashedAt.isNotNull())).get();
    return rows.map((row) => row.id).toList(growable: false);
  }

  /// Records that the user is finished with this note, so the account may
  /// drop it without waiting out the trash window.
  ///
  /// Asking again for a note already requested is not an error and writes
  /// nothing: the request is a standing instruction rather than an event, and
  /// emptying a trash that holds one is the ordinary way to reach that.
  Future<void> requestPurge(String noteId) async {
    await _db
        .into(_db.notePurgeRequests)
        .insert(
          NotePurgeRequestsCompanion.insert(recordId: noteId),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// The notes the user has asked to be rid of now.
  ///
  /// Read by the purge, beside the notes whose window has run out. A row
  /// stays until the delete lands, so a request made offline is owed rather
  /// than lost.
  Future<List<String>> purgeRequests() async {
    final rows = await _db.select(_db.notePurgeRequests).get();
    return rows.map((row) => row.recordId).toList(growable: false);
  }

  /// Drops the note row, its label links and any purge asked for it.
  ///
  /// A real delete rather than a state, unlike a label: a purged note is one
  /// the account has finished with, and every device reaches that conclusion
  /// from the same retention window rather than from a record it has to keep
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// The request goes with it because it has been answered. Left behind, it
  /// would keep naming a note this device no longer has, and every purge pass
  /// would ask the account to delete it again.
  Future<void> forget(String noteId) async {
    await (_db.delete(_db.notes)..where((t) => t.id.equals(noteId))).go();
    await (_db.delete(
      _db.noteLabels,
    )..where((t) => t.noteId.equals(noteId))).go();
    // The references go too, or they would go on naming blobs on behalf of
    // a note nobody holds, and [namedAmong] would keep answering that some
    // note still needs them.
    await (_db.delete(
      _db.noteAttachments,
    )..where((t) => t.noteId.equals(noteId))).go();
    await (_db.delete(
      _db.notePurgeRequests,
    )..where((t) => t.recordId.equals(noteId))).go();
  }

  /// Writes a brand new note.
  Future<void> insert(Note note) async {
    await _db
        .into(_db.notes)
        .insert(
          NotesCompanion.insert(
            id: note.id,
            title: Value(note.title),
            titleFolded: foldName(note.title),
            rank: note.rank,
            createdAt: note.createdAt,
            updatedAt: note.updatedAt,
          ),
        );
  }

  /// The lowest rank any note in the account holds, or null when there are
  /// none yet.
  ///
  /// Over every note -- archived and trashed included -- because a rank is
  /// one order across the whole account and a note can move between those
  /// views without being reordered. Filtering to the active list would mint
  /// a "top" that sits underneath an archived note the moment it comes back
  /// out.
  Future<String?> lowestRank() async {
    final lowest = _db.notes.rank.min();
    final row = await (_db.selectOnly(
      _db.notes,
    )..addColumns([lowest])).getSingle();
    return row.read(lowest);
  }

  /// Puts the note at [rank], stamps `updatedAt`, and says whether a row was
  /// there to move.
  ///
  /// One row, always: a drop computes a rank that already sorts between the
  /// note's new neighbours, so nothing around it is renumbered
  /// (`doc/adr/0015-ordering-via-rank-strings.md`). The stamp is the same
  /// reading [setColour] makes -- the note record changed, and the change is
  /// owed to the account.
  Future<bool> setRank(String noteId, String rank) async {
    final moved =
        await (_db.update(_db.notes)..where((t) => t.id.equals(noteId))).write(
          NotesCompanion(rank: Value(rank), updatedAt: Value(DateTime.now())),
        );
    return moved > 0;
  }

  /// Applies the fields the caller named, stamps `updatedAt`, and says
  /// whether a row was there to change.
  ///
  /// A field left null is left alone, so `update(noteId)` naming nothing is
  /// the stamp for a change that happened in another table.
  ///
  /// Trash state and colour are deliberately not among them, for one
  /// reason: a nullable parameter cannot say both "leave it alone" and
  /// "clear it", and both of those have a cleared state somebody chooses.
  /// [trash] and [restore] own the first, [setColour] the second.
  Future<bool> update(
    String noteId, {
    String? title,
    bool? pinned,
    bool? archived,
  }) async {
    final updated =
        await (_db.update(_db.notes)..where((t) => t.id.equals(noteId))).write(
          NotesCompanion(
            title: Value.absentIfNull(title),
            titleFolded: Value.absentIfNull(
              title == null ? null : foldName(title),
            ),
            pinned: Value.absentIfNull(pinned),
            archived: Value.absentIfNull(archived),
            updatedAt: Value(DateTime.now()),
          ),
        );
    return updated > 0;
  }

  /// Gives the note a colour, or takes it away, and says whether that
  /// changed anything.
  ///
  /// Its own method rather than a fourth parameter on [update], for the
  /// reason the comment there gives about trash state: Default is a real
  /// choice, so one nullable parameter cannot say both "leave it alone" and
  /// "clear it". Here null means Default, and it is the only thing it means.
  ///
  /// The value is written exactly as given. Whether it is a colour this
  /// build can render is `core/theme/note_palette.dart`'s question, asked
  /// when the note is drawn.
  Future<bool> setColour(String noteId, String? colour) async {
    final updated =
        await (_db.update(_db.notes)..where((t) => t.id.equals(noteId))).write(
          NotesCompanion(
            colour: Value(colour),
            updatedAt: Value(DateTime.now()),
          ),
        );
    return updated > 0;
  }

  /// Moves a note to the trash, stamping when, and says whether it moved.
  ///
  /// A note already in the trash is left with the stamp it has: the
  /// retention period runs from the moment the note was trashed, so
  /// re-stamping would postpone a purge that is already due. It reports no
  /// change, which is also true -- nothing about the note is different.
  Future<bool> trash(String noteId) async {
    final now = DateTime.now();
    final trashed =
        await (_db.update(
          _db.notes,
        )..where((t) => t.id.equals(noteId) & t.trashedAt.isNull())).write(
          NotesCompanion(trashedAt: Value(now), updatedAt: Value(now)),
        );
    return trashed > 0;
  }

  /// Takes a note back out of the trash, and says whether it came out.
  ///
  /// The note keeps everything else, including its history: restoring is a
  /// cleared stamp and nothing more
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  Future<bool> restore(String noteId) async {
    final restored =
        await (_db.update(
          _db.notes,
        )..where((t) => t.id.equals(noteId) & t.trashedAt.isNotNull())).write(
          NotesCompanion(
            trashedAt: const Value(null),
            updatedAt: Value(DateTime.now()),
          ),
        );
    return restored > 0;
  }

  /// Records that a note carries a label, and says whether that was news.
  ///
  /// The id is stored exactly as given rather than canonicalised --
  /// normalising here would show label edits nobody made in a note's retained
  /// history (`doc/adr/0018-records-on-the-wire.md`).
  Future<bool> linkLabel({
    required String noteId,
    required String labelId,
  }) async {
    final inserted = await _db
        .into(_db.noteLabels)
        .insert(
          NoteLabelsCompanion.insert(noteId: noteId, labelId: labelId),
          mode: InsertMode.insertOrIgnore,
        );
    return inserted > 0;
  }

  Future<bool> unlinkLabel({
    required String noteId,
    required String labelId,
  }) async {
    final removed = await (_db.delete(
      _db.noteLabels,
    )..where((t) => t.noteId.equals(noteId) & t.labelId.equals(labelId))).go();
    return removed > 0;
  }

  /// Makes the note row and its label set exactly what [snapshot] says.
  ///
  /// Blind and total, because a snapshot *is* the whole note as of its
  /// version (`doc/adr/0011-one-snapshot-per-note.md`): anything kept from
  /// the local row would be a field nobody chose to keep. Records arrive in
  /// sequence order, so last-write-wins needs no comparison here.
  ///
  /// Two callers, and the totality is what lets them share it: a version
  /// another device pushed, and a conflict copy being written for the first
  /// time (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// The document half is written by [NoteService], which owns the
  /// transaction the two share.
  Future<void> replace(String noteId, NoteSnapshot snapshot) async {
    await _db
        .into(_db.notes)
        .insertOnConflictUpdate(
          NotesCompanion.insert(
            id: noteId,
            title: Value(snapshot.title),
            titleFolded: foldName(snapshot.title),
            pinned: Value(snapshot.pinned),
            archived: Value(snapshot.archived),
            colour: Value(snapshot.colour),
            rank: snapshot.rank,
            trashedAt: Value(snapshot.trashedAt),
            createdAt: snapshot.createdAt,
            updatedAt: snapshot.updatedAt,
            forkedFromRecordId: Value(snapshot.forkedFrom?.recordId),
            forkedFromChangeId: Value(snapshot.forkedFrom?.changeId),
            copyCause: Value(snapshot.copyCause?.wireName),
          ),
        );
    await _replaceLabels(noteId, snapshot.labelIds);
    await _replaceAttachments(noteId, snapshot.attachments);
  }

  /// Joins each note to the labels it carries.
  ///
  /// A left join, so a note with no labels is still a row -- an inner join
  /// would silently drop every unlabelled note, which is most of them.
  /// Watching it re-runs when either table changes, so adding a label to a
  /// note updates the list without anything having to say so.
  JoinedSelectStatement<HasResultSet, dynamic> _withLabels(
    SimpleSelectStatement<$NotesTable, NoteRow> notes,
  ) {
    return notes.join([
      leftOuterJoin(
        _db.noteLabels,
        _db.noteLabels.noteId.equalsExp(_db.notes.id),
      ),
    ]);
  }

  /// The same, with the preview the document write stored beside it and the
  /// blobs the note holds.
  ///
  /// Left outer again, because a note nobody has opened has no document row;
  /// `documents` cannot multiply the result either way, since it is keyed by
  /// the note id. **`note_attachments` can**: it is a row per blob, and it
  /// cross-products with the label join -- three labels and four images are
  /// twelve rows for one note. [_groupRows] collapses both fan-outs, and the
  /// attachments are keyed by `position` there so a note does not draw each
  /// image once per label.
  ///
  /// Deliberately a second builder rather than a column added to
  /// [_withLabels]: drift re-runs a watched query whenever a table it reads
  /// changes, and `documents` is written on every editor transaction. The two
  /// card queries want exactly that -- typing should change the preview under
  /// the list, and a sibling's edit arriving over sync should move the one in
  /// the trash. The editor's own [watchNote] does not, and folding the join in
  /// would make it re-run per keystroke for a column it never reads.
  JoinedSelectStatement<HasResultSet, dynamic> _withLabelsAndPreview(
    SimpleSelectStatement<$NotesTable, NoteRow> notes,
  ) {
    final labelled = _withLabels(notes);
    return labelled.join([
      leftOuterJoin(
        _db.documents,
        _db.documents.noteId.equalsExp(_db.notes.id),
      ),
      leftOuterJoin(
        _db.noteAttachments,
        _db.noteAttachments.noteId.equalsExp(_db.notes.id),
      ),
    ]);
  }

  /// What one [NoteSortOrder] orders by, under the pinned term every order
  /// shares. A list rather than a term because no order is a single column:
  /// every one of them closes on `id`, and title needs four.
  ///
  /// Title orders by `title_folded`, not by `title`: SQLite's `BINARY`
  /// collation compares UTF-8 bytes, so `apple` would land after `Zoo` and
  /// `Ärzte` after both. `NOCASE` folds `A-Z` only and there is no ICU here,
  /// so the rule is stored on the row instead
  /// (`core/util/name_order.dart`).
  ///
  /// The two terms under it are the untitled tail. Most notes in Keep have
  /// no title, and an empty fold sorts before every letter, so leaving them
  /// where the alphabet puts them buries every titled note under them:
  /// `title_folded = ''` buckets them last (`0` before `1`), newest edited
  /// first within the bucket.
  ///
  /// **Every order closes on `id`**, because no column above it separates
  /// every pair of notes. `updatedAt` and `createdAt` are stored to the
  /// second, and a selection written in one transaction -- five notes
  /// coloured or trashed at once -- lands one stamp on all of them; every
  /// untitled note folds to the same empty string; and minting a `rank` is
  /// deterministic, so two devices that were offline when they made their
  /// first note hold the same one. With nothing underneath, SQLite is free
  /// to order such a run either way, and free to decide again on every
  /// emission.
  ///
  /// **[direction] reaches exactly one term per order**: the axis the order
  /// is named after -- `updatedAt`, `createdAt`, `titleFolded`. The terms
  /// beside it look every bit as flippable and are not. `title_folded = ''`
  /// is a bucketing rule and not a place in the alphabet, so reversing it
  /// answers "reverse the titles" with a screen of notes that have none;
  /// the title tail's `updatedAt` is the residual order of a bucket the
  /// user is not sorting; and the closing `id` is a tie-break, whose only
  /// job is to be stable.
  ///
  /// **[NoteSortOrder.manual] reaches none of them**: it is the order the
  /// user dragged the notes into, so there is nothing for a reversal to
  /// mean, and it is [NoteSortOrder.reversible]'s job to keep the sheet from
  /// offering one.
  List<OrderClauseGenerator<$NotesTable>> _termsFor(
    NoteSortOrder order,
    NoteSortDirection direction,
  ) {
    final axis = switch (direction) {
      NoteSortDirection.ascending => OrderingMode.asc,
      NoteSortDirection.descending => OrderingMode.desc,
    };
    return switch (order) {
      NoteSortOrder.manual => [
        (t) => OrderingTerm.asc(t.rank),
        (t) => OrderingTerm.asc(t.id),
      ],
      NoteSortOrder.lastEdited => [
        (t) => OrderingTerm(expression: t.updatedAt, mode: axis),
        (t) => OrderingTerm.asc(t.id),
      ],
      NoteSortOrder.dateCreated => [
        (t) => OrderingTerm(expression: t.createdAt, mode: axis),
        (t) => OrderingTerm.asc(t.id),
      ],
      NoteSortOrder.title => [
        (t) => OrderingTerm.asc(t.titleFolded.equals('')),
        (t) => OrderingTerm(expression: t.titleFolded, mode: axis),
        (t) => OrderingTerm.desc(t.updatedAt),
        (t) => OrderingTerm.asc(t.id),
      ],
    };
  }

  /// The requested note ids as a subquery, for a `NOT IN` that stays inside
  /// one statement -- and therefore inside one watched query.
  JoinedSelectStatement<HasResultSet, dynamic> _purgeRequested() =>
      _db.selectOnly(_db.notePurgeRequests)
        ..addColumns([_db.notePurgeRequests.recordId]);

  /// One note by id, labels joined. Shared by the read and the watch so the
  /// two cannot answer differently.
  JoinedSelectStatement<HasResultSet, dynamic> _selectNote(String id) {
    final notes = _db.select(_db.notes)..where((t) => t.id.equals(id));
    return _withLabels(notes);
  }

  /// The single note [_selectNote] found, or null when the row is gone. More
  /// than one is not reachable: the id is the primary key.
  Note? _onlyNote(List<TypedResult> rows) {
    final notes = _groupByNote(rows);
    return notes.isEmpty ? null : notes.single;
  }

  /// Collapses the joined rows back into one [Note] each, keeping the order
  /// the query returned them in.
  List<Note> _groupByNote(List<TypedResult> rows) {
    final grouped = _groupRows(rows);
    return [for (final entry in grouped) _toNote(entry.row, entry.labelIds)];
  }

  /// The same rows as what a card renders, on either screen: each note, the
  /// preview stored with its document, and the blobs it holds.
  List<NoteListItem> _groupByListItem(List<TypedResult> rows) {
    final grouped = _groupRows(rows);
    return [
      for (final entry in grouped)
        NoteListItem(
          note: _toNote(entry.row, entry.labelIds),
          preview: entry.preview,
          attachments: entry.attachments,
        ),
    ];
  }

  /// One entry per note, in the order the query returned them.
  ///
  /// **Two joins fan out and both are collapsed here.** The label join
  /// produces a row per label and the attachment join a row per blob, so a
  /// note carrying three labels and four images comes back as twelve rows of
  /// the same note. Labels are collected across those rows and would
  /// otherwise repeat four times each; attachments are collected *by
  /// `position`*, which is unique per note, so a blob contributes one entry
  /// however many labels multiplied it.
  ///
  /// The document join adds nothing to that: it contributes the same preview
  /// to every row of a note, and none at all to a note nobody has opened,
  /// which reads as the empty preview it renders.
  ///
  /// The preview column is wrapped and never parsed here: this runs once per
  /// note on every emission of a watched query, and `documents` is written on
  /// every editor transaction, so a preview that decoded on the way through
  /// would decode the whole account per keystroke
  /// (`domain/note_preview.dart`).
  List<
    ({
      NoteRow row,
      List<String> labelIds,
      NotePreview preview,
      List<NoteAttachment> attachments,
    })
  >
  _groupRows(List<TypedResult> rows) {
    final notes = <String, NoteRow>{};
    final labelIds = <String, Set<String>>{};
    final previews = <String, NotePreview>{};
    final attachments = <String, SplayTreeMap<int, NoteAttachment>>{};
    for (final row in rows) {
      final note = row.readTable(_db.notes);
      notes[note.id] = note;
      final labelId = row.readTableOrNull(_db.noteLabels)?.labelId;
      if (labelId != null) {
        labelIds.putIfAbsent(note.id, () => <String>{}).add(labelId);
      }
      final document = row.readTableOrNull(_db.documents);
      if (document != null) {
        previews[note.id] = NotePreview.stored(document.preview);
      }
      final attachment = row.readTableOrNull(_db.noteAttachments);
      if (attachment != null) {
        attachments.putIfAbsent(
          note.id,
          SplayTreeMap<int, NoteAttachment>.new,
        )[attachment.position] = _toAttachment(
          attachment,
        );
      }
    }
    return [
      for (final note in notes.values)
        (
          row: note,
          labelIds: labelIds[note.id]?.toList(growable: false) ?? const [],
          preview: previews[note.id] ?? NotePreview.empty,
          // Sorted by `position` and not by the order the join happened to
          // yield: this is the user's own order and the grid reads it
          // (`presentation/attachments/attachment_grid_plan.dart`).
          attachments:
              attachments[note.id]?.values.toList(growable: false) ?? const [],
        ),
    ];
  }

  /// Replaced wholesale rather than diffed: the labels a snapshot names are
  /// the complete set as of that version.
  Future<void> _replaceLabels(String noteId, List<String> labelIds) async {
    await (_db.delete(
      _db.noteLabels,
    )..where((t) => t.noteId.equals(noteId))).go();
    await _db.batch((batch) {
      batch.insertAll(_db.noteLabels, [
        for (final labelId in labelIds)
          NoteLabelsCompanion.insert(noteId: noteId, labelId: labelId),
      ], mode: InsertMode.insertOrIgnore);
    });
  }

  /// Replaced wholesale, for the same reason the labels are, and numbered
  /// from zero in the order the snapshot gives them.
  Future<void> _replaceAttachments(
    String noteId,
    List<NoteAttachment> attachments,
  ) async {
    await (_db.delete(
      _db.noteAttachments,
    )..where((t) => t.noteId.equals(noteId))).go();
    await _db.batch((batch) {
      batch.insertAll(_db.noteAttachments, [
        for (final (position, each) in attachments.indexed)
          _attachmentRow(noteId, position, each),
      ]);
    });
  }

  NoteAttachmentsCompanion _attachmentRow(
    String noteId,
    int position,
    NoteAttachment attachment,
  ) {
    return NoteAttachmentsCompanion.insert(
      noteId: noteId,
      position: position,
      ciphertextHash: attachment.ciphertextHash,
      mime: attachment.mime,
      width: Value(attachment.width),
      height: Value(attachment.height),
    );
  }

  Note _toNote(NoteRow row, List<String> labelIds) {
    return Note(
      id: row.id,
      title: row.title,
      pinned: row.pinned,
      archived: row.archived,
      labelIds: labelIds,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      rank: row.rank,
      colour: row.colour,
      trashedAt: row.trashedAt,
      copyCause: NoteCopyCause.fromWire(row.copyCause),
      forkedFrom: _forkOriginOf(row),
    );
  }
}
