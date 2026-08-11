import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../core/transactor.dart';
import '../../sync/domain/record_gateway.dart';
import '../../sync/domain/record_kind.dart';
import '../data/document_repository.dart';
import '../data/note_repository.dart';
import 'fork_origin.dart';
import 'note.dart';
import 'note_snapshot.dart';
import 'note_sort_order.dart';

/// The single funnel that mutates note-domain state.
///
/// Every method here writes the row and then tells [RecordGateway] the note
/// is owed to the account, in one transaction, so the sync queue can never
/// drift out of sync with what the UI reads and a process ending between the
/// two cannot leave an edit nothing will ever push
/// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
///
/// [applyRemote] is the one exception, and only to the publishing half: a
/// version another device already pushed is written here and deliberately
/// not marked dirty, or the device would push it straight back and never
/// settle.
///
/// **It covers the document half too.** The note and document domains stay
/// separate locally -- pinning does not touch the content, and typing does
/// not touch the note row -- but they travel as one record
/// (`doc/adr/0011-one-snapshot-per-note.md`), so no caller wants one without
/// the other and there is nothing for a second service to own.
class NoteService {
  NoteService({
    required NoteRepository notes,
    required DocumentRepository documents,
    required RecordGateway gateway,
    required Transactor transactor,
    Duration trashRetention = const Duration(days: 7),
    Uuid? uuid,
  }) : _notes = notes,
       _documents = documents,
       _gateway = gateway,
       _transactor = transactor,
       _trashRetention = trashRetention,
       _uuid = uuid ?? const Uuid();

  final NoteRepository _notes;
  final DocumentRepository _documents;
  final RecordGateway _gateway;
  final Transactor _transactor;

  /// How long a trashed note is kept before the account may drop it. Seven
  /// days, like Keep's.
  final Duration _trashRetention;

  final Uuid _uuid;

  final StreamController<String> _conflictCopies =
      StreamController<String>.broadcast();

  /// Closes the conflict notice. Called by `NotesModule`, which built this.
  void dispose() => unawaited(_conflictCopies.close());

  Stream<List<Note>> watchNotes({
    required bool archived,
    NoteSortOrder order = NoteSortOrder.lastEdited,
  }) => _notes.watchNotes(archived: archived, order: order);

  Stream<List<Note>> watchTrash() => _notes.watchTrash();

  Future<Note?> getNote(String id) => _notes.getNote(id);

  Future<Note> createNote() async {
    final now = DateTime.now();
    final note = Note(
      id: _uuid.v4(),
      title: '',
      pinned: false,
      archived: false,
      labelIds: const [],
      createdAt: now,
      updatedAt: now,
    );
    await _transactor.run(() async {
      await _notes.insert(note);
      await _gateway.markDirty(RecordKind.note, subject: note.id);
    });
    return note;
  }

  Future<void> updateTitle(String noteId, String title) =>
      _write(noteId, title: title);

  Future<void> togglePinned(String noteId) async {
    final note = await getNote(noteId);
    if (note == null) return;
    await _write(noteId, pinned: !note.pinned);
  }

  Future<void> toggleArchived(String noteId) async {
    final note = await getNote(noteId);
    if (note == null) return;
    await _write(noteId, archived: !note.archived);
  }

  /// Moves a note to the trash.
  ///
  /// This is an ordinary edit, not a deletion: it syncs as a snapshot like
  /// any other, so every device learns about it through normal sync and runs
  /// its own retention timer from the stamp the snapshot carries. Only once
  /// that elapses does a client ask the server to purge the note
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// A note already in the trash keeps the stamp it has, and queues nothing:
  /// re-trashing would postpone a purge that is already due.
  Future<void> trash(String noteId) =>
      _writeThenQueue(noteId, () => _notes.trash(noteId));

  /// Restores a trashed note, with its history intact.
  Future<void> restore(String noteId) =>
      _writeThenQueue(noteId, () => _notes.restore(noteId));

  /// Attaches a label to a note by id.
  ///
  /// The label itself is [LabelService]'s to create; this only records the
  /// reference.
  Future<void> addLabel({required String noteId, required String labelId}) {
    return _transactor.run(() async {
      if (await _notes.linkLabel(noteId: noteId, labelId: labelId)) {
        await touch(noteId);
      }
    });
  }

  Future<void> removeLabel({required String noteId, required String labelId}) {
    return _transactor.run(() async {
      if (await _notes.unlinkLabel(noteId: noteId, labelId: labelId)) {
        await touch(noteId);
      }
    });
  }

  /// Records that something about the note changed even though no column of
  /// its own did -- a label came or went, which lives in another table.
  Future<void> touch(String noteId) => _write(noteId);

  /// Overwrites a note with a version another device pushed.
  ///
  /// One transaction, so a note can never end up with one version's title
  /// and another's labels -- or with a body from a version whose title never
  /// arrived.
  Future<void> applyRemote(String noteId, NoteSnapshot snapshot) =>
      _transactor.run(() => _writeWholeNote(noteId, snapshot));

  /// Keeps a stale-based edit as a note of its own.
  ///
  /// The version the account moved on to is already this note; [forked] is
  /// the edit that was based on the version it replaced, and it becomes a
  /// new record rather than an overwrite, so neither side is lost
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). [basedOn] names the
  /// version they last agreed on, which is what makes the two comparable
  /// later.
  ///
  /// The copy is an ordinary note from here on: it syncs, it can be edited,
  /// and its own first version is a root -- it forked off a record, not off
  /// a version of itself. Only its title says what it is, until F013 gives
  /// the two sides a surface to be compared on.
  Future<void> keepBoth(
    String noteId,
    NoteSnapshot forked, {
    required String basedOn,
  }) async {
    final copyId = _uuid.v4();
    final copy = NoteSnapshot(
      title: _conflictedTitle(forked.title),
      pinned: forked.pinned,
      archived: forked.archived,
      labelIds: forked.labelIds,
      createdAt: forked.createdAt,
      // The user's own edit time, not now: this is the version they typed,
      // and the list is ordered by when a note was last written to.
      updatedAt: forked.updatedAt,
      trashedAt: forked.trashedAt,
      // Deliberately unranked. A rank is a position among siblings, and two
      // notes claiming one position is exactly the ambiguity rank strings
      // exist to remove (`doc/adr/0015-ordering-via-rank-strings.md`).
      forkedFrom: ForkOrigin(recordId: noteId, changeId: basedOn),
      document: forked.document,
    );
    await _transactor.run(() async {
      await _writeWholeNote(copyId, copy);
      await _gateway.markDirty(RecordKind.note, subject: copyId);
    });
    _conflictCopies.add(copyId);
  }

  /// Says a conflict copy now exists, so the shell can tell the user
  /// without interrupting them.
  ///
  /// Broadcast and without replay: keep-both is automatic and already
  /// durable by the time this fires, so a notice nobody was around to see is
  /// a missed notice rather than a lost edit. The copy itself is the durable
  /// surface (`doc/adr/0027-fork-detection-and-resolution.md`).
  Stream<String> get conflictCopies => _conflictCopies.stream;

  /// Marks a copy as one, without hiding what it holds.
  ///
  /// The prefix rather than a suffix, so the two sides do not read as the
  /// same note in a list that truncates titles.
  String _conflictedTitle(String title) =>
      title.isEmpty ? 'Conflicted copy' : 'Conflicted copy: $title';

  /// Writes both halves of a note from one snapshot.
  ///
  /// A snapshot with no document is a note nobody has opened, which is not
  /// the same as one whose content was emptied -- so the local row is left
  /// alone rather than cleared.
  ///
  /// Runs inside the caller's transaction, because the two halves of a note
  /// are one record and must land together.
  Future<void> _writeWholeNote(String noteId, NoteSnapshot snapshot) async {
    await _notes.replace(noteId, snapshot);
    final document = snapshot.document;
    if (document == null) return;
    await _documents.store(
      noteId: noteId,
      documentJson: document,
      updatedAt: snapshot.updatedAt,
    );
  }

  /// The note as the record it becomes, or null when it no longer exists --
  /// a note deleted between the edit and the snapshot has nothing to say.
  ///
  /// Both halves, because they travel as one record
  /// (`doc/adr/0011-one-snapshot-per-note.md`). Read when the edits stop
  /// rather than when they happen, so a burst of them becomes one version.
  Future<NoteSnapshot?> snapshot(String noteId) async =>
      _notes.snapshot(noteId, document: await _documents.loadDocument(noteId));

  Future<String?> loadDocumentJson(String noteId) =>
      _documents.loadDocumentJson(noteId);

  /// Notes whose time in the trash has run out.
  ///
  /// Every device runs the same window against the same `trashedAt`, which it
  /// read out of the same snapshot, so they agree on what has expired without
  /// comparing clocks or coordinating
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). Deletion has
  /// already converged by then; dropping the record only reclaims storage.
  Future<List<String>> trashedPastRetention() {
    final cutoff = DateTime.now().subtract(_trashRetention);
    return _notes.trashedBefore(cutoff);
  }

  /// Drops every local trace of a note the account has deleted.
  ///
  /// One transaction, so a note cannot lose its row and keep its content.
  /// Nothing is marked dirty: the account has already decided, and a snapshot
  /// of a purged note would resurrect it on the next device to see it.
  Future<void> forget(String noteId) {
    return _transactor.run(() async {
      await _notes.forget(noteId);
      await _documents.forget(noteId);
    });
  }

  /// Overwrites the note's document and queues the note.
  ///
  /// What gets queued is the *whole* note, title and labels included, because
  /// that is the unit the wire deals in.
  Future<void> recordTransaction({
    required String noteId,
    required Map<String, Object?> documentJson,
  }) {
    return _transactor.run(() async {
      await _documents.store(
        noteId: noteId,
        documentJson: documentJson,
        updatedAt: DateTime.now(),
      );
      await _gateway.markDirty(RecordKind.note, subject: noteId);
    });
  }

  /// Queues any pending snapshot immediately, bypassing the debounce window.
  ///
  /// Called when an `EditorSession` closes so a change isn't lost to a timer
  /// that never got to fire -- and so the version a user would recognise as
  /// "what I wrote" is the one that reaches their history.
  Future<void> flushPending(String noteId) =>
      _gateway.flush(RecordKind.note, subject: noteId);

  /// Applies the fields the caller named and stamps `updatedAt`.
  Future<void> _write(
    String noteId, {
    String? title,
    bool? pinned,
    bool? archived,
  }) {
    return _writeThenQueue(
      noteId,
      () => _notes.update(
        noteId,
        title: title,
        pinned: pinned,
        archived: archived,
      ),
    );
  }

  /// Runs one row write and queues the note when it reports a change.
  ///
  /// Every mutation goes through here so that "write the row, then queue" is
  /// one step rather than a pairing each caller has to remember. A write that
  /// changed nothing queues nothing: there is no version to push for an edit
  /// that did not happen.
  Future<void> _writeThenQueue(String noteId, Future<bool> Function() write) {
    return _transactor.run(() async {
      final changed = await write();
      if (changed) await _gateway.markDirty(RecordKind.note, subject: noteId);
    });
  }
}
