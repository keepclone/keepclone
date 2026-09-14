import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../../core/transactor.dart';
import '../../core/util/latest_again_on.dart';
import '../../core/util/rank_between.dart';
import '../../settings/domain/client_settings.dart';
import '../../sync/domain/blob_service.dart';
import '../../sync/domain/blob_store.dart';
import '../../sync/domain/deleted_record.dart';
import '../../sync/domain/record_gateway.dart';
import '../../sync/domain/record_kind.dart';
import '../data/document_repository.dart';
import '../data/held_note_version_repository.dart';
import '../data/note_repository.dart';
import 'fork_lineage.dart';
import 'fork_origin.dart';
import 'note.dart';
import 'note_attachment.dart';
import 'note_content.dart';
import 'note_copy_cause.dart';
import 'note_copy_mark.dart';
import 'note_copy_notice.dart';
import 'note_list_item.dart';
import 'note_snapshot.dart';
import 'note_sort_direction.dart';
import 'note_sort_order.dart';

/// What a device runs the trash on before anything tells it otherwise.
///
/// The same seven days `ClientSettings` returns for an account that has never
/// changed the setting, named once so the two cannot drift apart. A function
/// rather than a value because what it stands in for is a reader.
Duration _shippedTrashWindow() => ClientSettings.defaultTrashWindow;

/// The default [NoteService] pipeline: nobody signed in, so nothing to seal
/// with.
BlobService? _noBlobService() => null;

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
    required HeldNoteVersionRepository heldVersions,
    required RecordGateway gateway,
    required Transactor transactor,
    required BlobStore blobStore,
    Duration Function() trashWindow = _shippedTrashWindow,
    BlobService? Function() blobService = _noBlobService,
    Uuid? uuid,
    Logger? logger,
  }) : _notes = notes,
       _documents = documents,
       _held = heldVersions,
       _gateway = gateway,
       _transactor = transactor,
       _blobStore = blobStore,
       _trashWindow = trashWindow,
       _blobService = blobService,
       _uuid = uuid ?? const Uuid(),
       _logger = logger ?? Logger('NoteService');

  final NoteRepository _notes;
  final DocumentRepository _documents;
  final HeldNoteVersionRepository _held;
  final RecordGateway _gateway;
  final Transactor _transactor;

  /// Where the deletes this domain's acts decide on are queued, and what the
  /// account has said about deleted pictures.
  ///
  /// **Required, and deliberately**, for the reason `SyncEngine` requires the
  /// callback that sends deletes: a composition that queued nothing would
  /// free no storage when a picture is removed, with nothing on screen saying
  /// so. One store for the whole app and not the per-session pipeline, so a
  /// picture removed with nobody signed in still owes its delete
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
  final BlobStore _blobStore;

  /// How long a trashed note is kept before the account may drop it.
  ///
  /// Read at the moment it is needed rather than held, because it is an
  /// account setting the user can change while this service is alive
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). `NotesModule`
  /// wires it to `SettingsService`; the default is what a device acts on
  /// before it has heard otherwise.
  final Duration Function() _trashWindow;

  /// The account's attachment pipeline, asked for at the moment a copy needs
  /// a picture sealed again, or null with nobody signed in.
  ///
  /// Asked rather than held, because it belongs to one session and this
  /// service outlives every one of them (`SyncModule.blobService`).
  final BlobService? Function() _blobService;

  final Uuid _uuid;

  final Logger _logger;

  final StreamController<NoteCopyNotice> _copyNotices =
      StreamController<NoteCopyNotice>.broadcast();

  final StreamController<String> _remoteApplies =
      StreamController<String>.broadcast();

  final StreamController<String> _discards =
      StreamController<String>.broadcast();

  /// The notes with an editor open on them.
  ///
  /// In memory and nowhere else: a session cannot outlive the process that
  /// holds it, so a set that survived one would only ever be wrong. What
  /// *is* written down is the version a session made this device wait on
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  final Set<String> _openNotes = {};

  /// The notes this process has held a version for.
  ///
  /// A shortcut, not the record: the table is. Closing an editor happens on
  /// every screen pop and asks this question every time, and only a hold
  /// made in *this* process adds to it, including one for a note a previous
  /// process left holding. So anything the table holds and this set does not
  /// was left by a previous process and not held again since, and
  /// [releaseHeldVersions] takes those at launch.
  final Set<String> _heldNotes = {};

  /// Every closed editor's settle still running ([trackSettle]).
  final Set<Future<void>> _settles = {};

  /// The launch's release of held versions, while it runs.
  Future<void>? _releasing;

  /// Whether signing out has stopped this service writing ([stopWriting]).
  bool _writingStopped = false;

  /// Says something happened, unless there is nothing left to say it to.
  ///
  /// A session settles after its screen is gone, and the app can be torn down
  /// in between — signing out, or the process ending — which closes these.
  /// Everything announced here is already durable by the time it fires, so a
  /// notice that finds nobody is a missed sentence rather than a lost edit.
  void _announce<T>(StreamController<T> notices, T notice) {
    if (notices.isClosed) return;
    notices.add(notice);
  }

  /// Closes what this service publishes. Called by `NotesModule`, which
  /// built it.
  void dispose() {
    unawaited(_copyNotices.close());
    unawaited(_remoteApplies.close());
    unawaited(_discards.close());
  }

  /// The notes list, as its cards draw it.
  ///
  /// **Without the pictures the account has said are deleted**, and again
  /// each time it says so of another one: a card lays out without such a
  /// picture rather than drawing a tile that will never fill
  /// ([_drawnWithoutDeleted]).
  Stream<List<NoteListItem>> watchNotes({
    required bool archived,
    NoteSortOrder order = NoteSortOrder.lastEdited,
    NoteSortDirection? direction,
  }) => _drawnWithoutDeleted(
    _notes.watchNotes(archived: archived, order: order, direction: direction),
    _itemsWithoutDeleted,
  );

  /// The trash, as its cards draw it, without deleted pictures for the
  /// reason [watchNotes] leaves them out.
  Stream<List<NoteListItem>> watchTrash() =>
      _drawnWithoutDeleted(_notes.watchTrash(), _itemsWithoutDeleted);

  Future<Note?> getNote(String id) => _notes.getNote(id);

  /// One note as a card renders it, or null when it is gone.
  ///
  /// What the conflict review compares the two sides with: the same read
  /// model the lists are built from, so the review shows what a card shows
  /// and there is no second description of a note to keep in step. Deleted
  /// pictures are left out as they are from the lists.
  Future<NoteListItem?> listItem(String id) async {
    final item = await _notes.listItem(id);
    return item == null ? null : _itemWithoutDeleted(item);
  }

  /// One note, and every later state of it. Null once the row is gone.
  ///
  /// What an open editor reads. A session that patched its own copy after a
  /// write would fork from the row it is displaying -- and did, in
  /// `updatedAt`, which the list sorts by.
  Stream<Note?> watchNote(String id) => _notes.watchNote(id);

  Future<Note> createNote() async {
    final now = DateTime.now();
    late Note note;
    await _transactor.run(() async {
      note = Note(
        id: _uuid.v4(),
        title: '',
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: now,
        updatedAt: now,
        rank: await _mintTopRank(),
      );
      await _notes.insert(note);
      await _gateway.markDirty(RecordKind.note, subject: note.id);
    });
    return note;
  }

  /// A rank above every note this device knows about.
  ///
  /// **Everything created here is created at the top**: a new note, a
  /// conflict copy, and a copy restored after another device deleted the
  /// original. One rule, and the only one that can cover all three --
  /// `resolveDeleted` has no surviving original for a copy to sit beside.
  ///
  /// Called inside the transaction that does the insert, so the note it
  /// reads the lowest rank from cannot be inserted between the two.
  ///
  /// It is deterministic, so two devices that were offline when they made
  /// their first note mint the same string. That tie is accepted and broken
  /// by id in the query (`data/note_repository.dart`); a suffix here would
  /// make it unlikely rather than impossible, since two concurrent drags
  /// into one slot tie whatever minting does.
  Future<String> _mintTopRank() async =>
      rankBetween(null, await _notes.lowestRank());

  /// Moves the note to [rank], which is one row and one record.
  ///
  /// The rank is computed by the caller from the notes the drop landed
  /// between, because the list already holds them
  /// (`presentation/notes_list/layout/note_reorder_drag.dart`). Nothing
  /// around the note is renumbered: that is the whole point of ranking with
  /// strings (`doc/adr/0015-ordering-via-rank-strings.md`).
  Future<void> setRank(String noteId, String rank) =>
      _writeThenQueue(noteId, () => _notes.setRank(noteId, rank));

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

  /// Gives the note a colour, or takes it away with null for Default.
  ///
  /// **The note is read first, and a value it already has writes nothing.**
  /// The palette applies on tap and stays open, so a user comparing five
  /// colours comes back to the one they started on; without this that round
  /// trip would queue a version per tap and stamp `updatedAt` each time,
  /// moving the note up a list it never changed in. The debounce coalesces
  /// the taps that *do* change something
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`), which makes trying
  /// colours no worse than typing.
  ///
  /// [colour] is stored exactly as given. What it renders as, and whether
  /// this build can render it at all, is the palette's question and is asked
  /// when the note is drawn (`core/theme/note_palette.dart`).
  Future<void> setColour(String noteId, String? colour) async {
    final note = await getNote(noteId);
    if (note == null || note.colour == colour) return;
    await _writeThenQueue(noteId, () => _notes.setColour(noteId, colour));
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

  /// Pins every note in [noteIds], or unpins every one of them.
  ///
  /// A value rather than a toggle, because the selection it comes from can
  /// be mixed, and ten toggles over a mixed selection invert each note
  /// instead of doing what the user pressed. Which value it is, is the
  /// selection bar's question
  /// (`notes/presentation/notes_list/widgets/selection_app_bar.dart`).
  Future<void> setPinned(Iterable<String> noteIds, {required bool pinned}) =>
      _overEach(noteIds, (noteId) => _write(noteId, pinned: pinned));

  /// Archives every note in [noteIds], or takes every one of them back out.
  Future<void> setArchived(
    Iterable<String> noteIds, {
    required bool archived,
  }) => _overEach(noteIds, (noteId) => _write(noteId, archived: archived));

  /// Gives every note in [noteIds] the same colour, or clears them all.
  Future<void> setColourOfAll(Iterable<String> noteIds, String? colour) =>
      _overEach(noteIds, (noteId) => setColour(noteId, colour));

  /// Moves every note in [noteIds] to the trash.
  Future<void> trashAll(Iterable<String> noteIds) => _overEach(noteIds, trash);

  /// Takes every note in [noteIds] back out of the trash, which is what the
  /// undo beside "moved to trash" asks for.
  Future<void> restoreAll(Iterable<String> noteIds) =>
      _overEach(noteIds, restore);

  /// Runs [write] for every note named, so a selection changes whole or not
  /// at all.
  ///
  /// Ten notes are ten rows, ten snapshots and ten outbox rows however this
  /// is written -- a note is the unit of sync
  /// (`doc/adr/0011-one-snapshot-per-note.md`) -- so the transaction buys
  /// atomicity and nothing else, which is what it is for.
  ///
  /// [Transactor] is reentrant, so the per-note writes above nest into this
  /// transaction rather than opening one each. That is what lets a batch
  /// reuse them: every `markDirty` still lands inside the transaction that
  /// wrote the row it promises
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<void> _overEach(
    Iterable<String> noteIds,
    Future<void> Function(String noteId) write,
  ) {
    return _transactor.run(() async {
      for (final noteId in noteIds) {
        await write(noteId);
      }
    });
  }

  /// Asks for a note to be dropped now rather than at the end of its time in
  /// the trash.
  ///
  /// The purge is the same act it has always been -- `DELETE
  /// /sync/records/{id}`, one tombstone, and every device dropping the note
  /// on its next pull. What this adds is a second reason to run it, and it
  /// runs at the next flush rather than here: sync asks this domain what it
  /// has finished with, and the notes domain never reaches for the transport
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`,
  /// `doc/adr/0023-records-route-to-their-domain.md`).
  ///
  /// The request is device-local and lives only between the tap and that
  /// flush, so a device that is offline owes the purge rather than losing it.
  Future<void> deleteForever(String noteId) =>
      _transactor.run(() => _requestPurge(noteId));

  /// Asks for every note in the trash at once, which is all emptying it is.
  ///
  /// One transaction, so the trash is emptied or it is not. The deletes
  /// themselves are one call per note on the next flush, and a partial
  /// failure simply leaves the rest requested and retried
  /// (`SyncEngine._purgeFinishedRecords`).
  Future<void> emptyTrash() {
    return _transactor.run(() async {
      for (final noteId in await _notes.trashedIds()) {
        await _requestPurge(noteId);
      }
    });
  }

  /// Writes the request and withdraws what the note still owes the account.
  ///
  /// The withdrawal is not tidying: a snapshot queued before the tap would
  /// otherwise push a version of a note that is being destroyed, and on a
  /// sibling that version would arrive after the tombstone.
  Future<void> _requestPurge(String noteId) async {
    await _notes.requestPurge(noteId);
    await _gateway.withdraw(RecordKind.note, subject: noteId);
  }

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

  /// Puts one label on every note in [noteIds], in one transaction.
  ///
  /// A note that already carries it is left alone by [addLabel], which is
  /// what makes ticking a row over a mixed selection put the label on the
  /// notes missing it and nothing more.
  Future<void> addLabelToAll({
    required Iterable<String> noteIds,
    required String labelId,
  }) => _overEach(
    noteIds,
    (noteId) => addLabel(noteId: noteId, labelId: labelId),
  );

  /// Takes every id in [labelIds] off every note in [noteIds].
  ///
  /// **A plural of ids, not of labels.** A note can carry both sides of a
  /// merge, so taking one label off a selection means unlinking every raw id
  /// that resolves to it -- which is [LabelIndex.idsResolvingTo]'s answer and
  /// the caller's to work out, since only the caller has the index.
  ///
  /// One [touch] per note whatever the number of links that moved: a note is
  /// one record, and the same note touched twice would queue the same
  /// version twice.
  Future<void> removeLabelsFromAll({
    required Iterable<String> noteIds,
    required Iterable<String> labelIds,
  }) => _overEach(noteIds, (noteId) => _unlinkAll(noteId, labelIds));

  Future<void> _unlinkAll(String noteId, Iterable<String> labelIds) async {
    var unlinked = false;
    for (final labelId in labelIds) {
      if (await _notes.unlinkLabel(noteId: noteId, labelId: labelId)) {
        unlinked = true;
      }
    }
    if (unlinked) await touch(noteId);
  }

  /// Puts a blob on a note, and says nothing about where its bytes are.
  ///
  /// The bytes are [BlobService]'s: they are sealed and kept before this is
  /// called, and delivered on their own pass beside the record flush. What
  /// this adds is the reference, and the note goes out with it at once
  /// whether or not the account has the bytes yet
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §6). Until
  /// this commits, the sealed blob is named by nothing and no upload sends
  /// it.
  ///
  /// A note that already holds this blob is left alone, the way a note that
  /// already carries a label is.
  Future<void> attach(String noteId, NoteAttachment attachment) {
    return _transactor.run(() async {
      if (await _notes.addAttachment(noteId, attachment)) {
        await touch(noteId);
      }
    });
  }

  /// Takes a blob off a note, and deletes it.
  ///
  /// **Removing a picture deletes it.** An attachment belongs to one note, so
  /// the entry this drops is the last one naming the blob, and the delete is
  /// queued in the same transaction ([_deleteDropped]). The bytes go and the
  /// server hears at the next flush
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5). Asking
  /// the user first is the viewer's.
  ///
  /// **What is dropped is read from the table, never from what was drawn.**
  /// A picture left out of the editor's grid because the account said it is
  /// deleted is still on the note, and detaching another one keeps it there.
  Future<void> detach(String noteId, String ciphertextHash) {
    return _transactor.run(() async {
      if (await _notes.removeAttachment(noteId, ciphertextHash)) {
        await touch(noteId);
        await _deleteDropped({ciphertextHash});
      }
    });
  }

  /// The blobs a note holds, and every later set of them, as the editor
  /// draws them.
  ///
  /// What an open editor draws its grid from, and what the viewer it opens
  /// swipes across. The lists read theirs off the card's own value instead
  /// ([NoteListItem.attachments]), because a card has to be measurable before
  /// it is built and a stream per card is not that
  /// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`).
  ///
  /// Without the pictures the account has said are deleted, for the reason
  /// [watchNotes] leaves them out -- and for drawing only. Every write reads
  /// the note's list from the table.
  Stream<List<NoteAttachment>> watchAttachments(String noteId) =>
      _drawnWithoutDeleted(
        _notes.watchAttachments(noteId),
        _attachmentsWithoutDeleted,
      );

  /// [rows] with deleted pictures left out by [leaveOut], and again each time
  /// the account says another address is deleted.
  ///
  /// **The one place the notes domain filters by what the account said, and
  /// it filters only what is drawn.** No write builds an attachment list from
  /// a stream this returns: an entry filtered out of one is still on the
  /// note, is still pushed, and is never queued for a delete. This device did
  /// not remove that picture, and the device that did owes the delete
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
  Stream<T> _drawnWithoutDeleted<T>(Stream<T> rows, T Function(T) leaveOut) =>
      latestAgainOn(rows, _blobStore.deletedOnAccountGrew).map(leaveOut);

  List<NoteListItem> _itemsWithoutDeleted(List<NoteListItem> items) => [
    for (final item in items) _itemWithoutDeleted(item),
  ];

  /// [item] itself when none of its pictures is deleted, so a card measured
  /// once is not measured again for nothing.
  NoteListItem _itemWithoutDeleted(NoteListItem item) {
    final drawn = _attachmentsWithoutDeleted(item.attachments);
    if (drawn.length == item.attachments.length) return item;
    return item.copyWith(attachments: drawn);
  }

  List<NoteAttachment> _attachmentsWithoutDeleted(
    List<NoteAttachment> attachments,
  ) => [
    for (final attachment in attachments)
      if (!_blobStore.isDeletedOnAccount(attachment.ciphertextHash)) attachment,
  ];

  /// Queues a delete for every address in [dropped] that no note names now.
  ///
  /// **The one rule for which writes delete a blob**: a local write drops an
  /// entry from a note's list and the same write did not move it to another
  /// note (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
  /// "Moved" needs no bookkeeping of its own. It is read off the tables at
  /// the end of the write, inside its transaction, so an address another
  /// note names by then went to that note.
  ///
  /// Called by this device's own acts, and by nothing that applies a version
  /// from the account: detaching a picture, keep mine, and a note leaving the
  /// device. It takes no flag saying whose act it is, because a caller that
  /// seems to need one is applying a version, and applying deletes nothing.
  ///
  /// **Inside the caller's transaction, and rows only**
  /// ([BlobStore.queueDelete]).
  Future<void> _deleteDropped(Set<String> dropped) async {
    final named = await _notes.namedAmong(dropped);
    for (final address in dropped.difference(named)) {
      await _blobStore.queueDelete(address);
    }
  }

  /// Which of [ciphertextHashes] some note on this device names, trashed
  /// notes included, or a version held for one names.
  ///
  /// Put by sync through the record gateway, and **wider than the rule
  /// above**, which reads note rows only. Sync asks whether a blob is worth
  /// uploading, which pending blobs the launch may drop, what signing out
  /// warns about and which confirmed blobs may leave the device, and a held
  /// version answers all four: it is a version from the account, and it is
  /// what the note becomes once its editor closes. So a picture a sibling
  /// added while this device typed into the note is downloaded before the
  /// editor closes, and is not freed in between. The delete rule must not
  /// hear it: applying a version deletes nothing, and a held one is not
  /// even applied yet.
  Future<Set<String>> namedAmong(Set<String> ciphertextHashes) async {
    if (ciphertextHashes.isEmpty) return const {};
    final named = await _notes.namedAmong(ciphertextHashes);
    final held = (await _addressesHeld()).values.expand((each) => each);
    return {...named, ...held.where(ciphertextHashes.contains)};
  }

  /// Which note on this device names each of [ciphertextHashes], trashed
  /// notes included, as the addresses each names among them.
  ///
  /// Put by sync through the record gateway, to point at the note a picture
  /// the server refused is on. **Narrower than [namedAmong]**: a held
  /// version is the account's, and a picture sync has something to say about
  /// was sealed on this device and is on one of its own note rows.
  Future<Map<String, Set<String>>> notesNamingAmong(
    Set<String> ciphertextHashes,
  ) async {
    if (ciphertextHashes.isEmpty) return const {};
    return _notes.notesNamingAmong(ciphertextHashes);
  }

  /// Every blob address a note on this device names, trashed notes and held
  /// versions included: the most recently updated note's first.
  ///
  /// What a device keeping every attachment downloads, in the order it
  /// downloads them (`doc/adr/0014-attachments-as-content-addressed-blobs.md`
  /// §8). A held version's pictures come right after its note's own, since
  /// it is that note's next version; a held version whose note names none
  /// comes first, because a note holding a version is one somebody was just
  /// typing into.
  Future<List<String>> addressesNamed() async {
    final held = await _addressesHeld();
    final byNote = <String, List<String>>{};
    for (final row in await _notes.attachmentsNewestFirst()) {
      byNote.putIfAbsent(row.noteId, () => []).add(row.ciphertextHash);
    }
    final named = <String>{
      for (final version in held.entries)
        if (!byNote.containsKey(version.key)) ...version.value,
    };
    for (final MapEntry(key: noteId, value: own) in byNote.entries) {
      named
        ..addAll(own)
        ..addAll(held[noteId] ?? const {});
    }
    return named.toList(growable: false);
  }

  /// What each held version names, by the note it is held for.
  ///
  /// Read defensively ([NoteAttachment.addressesIn]): a held version is the
  /// arriving payload as it was received, which this build has not read yet.
  Future<Map<String, Set<String>>> _addressesHeld() async => {
    for (final held in await _held.all())
      held.noteId: NoteAttachment.addressesIn(held.payload['attachments']),
  };

  /// Records that something about the note changed even though no column of
  /// its own did -- a label came or went, which lives in another table.
  Future<void> touch(String noteId) => _write(noteId);

  /// Overwrites a note with a version another device pushed.
  ///
  /// One transaction, so a note can never end up with one version's title
  /// and another's labels -- or with a body from a version whose title never
  /// arrived.
  ///
  /// A session open on the note is told, so it can show what just arrived
  /// rather than go on displaying what it loaded. It only ever gets here
  /// with nothing unassembled — a session mid-edit has the version held
  /// instead (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  Future<void> applyRemote(String noteId, NoteSnapshot snapshot) async {
    await _transactor.run(() => _writeWholeNote(noteId, snapshot));
    if (_openNotes.contains(noteId)) _announce(_remoteApplies, noteId);
  }

  /// Says an editor has this note open.
  ///
  /// What it buys is the hold: while a session is open *and* the note owes a
  /// snapshot nobody has taken, an arriving version waits rather than being
  /// written under a live cursor.
  void beginSession(String noteId) => _openNotes.add(noteId);

  /// Holds on to [settle], a closed editor's settle, until it ends.
  ///
  /// **A settle outlives its screen**: it waits for the writes the session
  /// still had running — a keystroke, a picture being sealed, which takes
  /// seconds — and then ends the session, which commits or releases the
  /// note. Nothing may make the screen wait for that, so nothing does, and
  /// this is what lets signing out wait for it instead ([settleSessions]).
  /// The session decides what the settle waits for; this only holds it.
  ///
  /// [settle] is meant not to throw, and a failure that escapes it anyway is
  /// logged here, so that nothing waiting on it fails for it. Returns the
  /// held future.
  Future<void> trackSettle(Future<void> settle) {
    final held = settle.then(
      (_) {},
      onError: (Object error, StackTrace stackTrace) =>
          _logger.severe('a closed editor failed to settle', error, stackTrace),
    );
    _settles.add(held);
    unawaited(held.whenComplete(() => _settles.remove(held)));
    return held;
  }

  /// Completes once no closed editor is still settling, which is at once
  /// when none is.
  ///
  /// Stops nothing: what a settle writes is written, and a snapshot it takes
  /// is queued. For signing out, which counts what it would lose after this.
  Future<void> settleSessions() async {
    while (_settles.isNotEmpty) {
      await Future.wait(List.of(_settles));
    }
  }

  /// Completes once no closed editor is settling and no release of held
  /// versions is running, and releases none until [resumeWriting].
  ///
  /// For signing out, which empties the database after this. **A settle is
  /// waited for, never refused**: one that began before the sign-out is
  /// exactly what would write after the clear, and none can begin while the
  /// account screen covers the list every editor is opened from. A release
  /// under way ends before its next note, and one that starts while stopped
  /// releases nothing; the held rows are cleared with everything else, or
  /// taken at the next launch.
  Future<void> stopWriting() async {
    _writingStopped = true;
    await settleSessions();
    final releasing = _releasing;
    if (releasing != null) await releasing.then((_) {}, onError: _ignore);
  }

  /// Undoes [stopWriting] for a sign-out that did not finish.
  ///
  /// Nothing is released again in this process: the launch's release runs
  /// once, and what it left is taken at the next launch.
  void resumeWriting() => _writingStopped = false;

  /// A failure that belongs to whoever started the work, not to the one
  /// waiting for it to end.
  static void _ignore(Object _) {}

  /// Says the editor has closed, and settles what happened while it was open.
  ///
  /// A note the session was opened on at its creation and that never got any
  /// content is **discarded** first — see [_discardIfEmpty], which is what
  /// [discardIfEmpty] asks for. Then either a version waited for this moment
  /// — in which case it becomes the note and the text on screen becomes a
  /// conflict copy — or nothing did, and this is the commit on close that has
  /// always happened here
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  ///
  /// **The discard goes before that commit**, so the version it takes is the
  /// trashed note rather than an empty live one the trashing would have to
  /// correct a moment later.
  ///
  /// [discardIfEmpty] is the caller saying the note is a new one, not that it
  /// is empty: whether it holds anything is read here, from the database.
  ///
  /// **The note stops being open before its release runs, and it does not
  /// stop holding.** A version arriving in between is held rather than
  /// applied, and the release reads what is held inside its own transaction
  /// ([_release]), so the newest version is the one that becomes the note.
  ///
  /// **The copy's pictures are sealed before any of that**, while the note is
  /// still open ([_attachmentsForReleaseCopy]). Sealing lasts as long as the
  /// pictures are large, and a version arriving meanwhile is held like any
  /// other.
  Future<void> endSession(String noteId, {bool discardIfEmpty = false}) async {
    final sealedWhileOpen = _heldNotes.contains(noteId)
        ? await _attachmentsForReleaseCopy(noteId)
        : null;
    _openNotes.remove(noteId);
    if (discardIfEmpty) await _discardIfEmpty(noteId);
    if (!_heldNotes.contains(noteId)) {
      await flushPending(noteId);
      return;
    }
    // Asked again when nothing was held at the first look, because a version
    // may have been held since. Nothing held now stays so, and the release
    // then has nothing to copy.
    final copyAttachments =
        sealedWhileOpen ?? await _attachmentsForReleaseCopy(noteId);
    await _release(noteId, copyAttachments: copyAttachments ?? const []);
  }

  /// Throws away a note nobody ever wrote in.
  ///
  /// **Discarding is trashing**, which is what Keep does: the note was
  /// created, and backing out of it without writing anything puts it in the
  /// trash rather than deleting it outright. So it needs nothing of its own —
  /// it is [trash], and every device converges on it through an ordinary
  /// snapshot and drops it seven days later
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// Only a note created for the session that is now ending: an existing note
  /// the user emptied is an edit, and stays.
  ///
  /// **What it holds is read here rather than taken from the editor.** The
  /// last keystroke's write has committed by the time this runs — drift
  /// serialises them — and a note kept or thrown away on a stale reading is
  /// the one mistake this must not make.
  Future<void> _discardIfEmpty(String noteId) async {
    final note = await getNote(noteId);
    if (note == null) return;
    final document = await _documents.loadDocument(noteId);
    final content = holdsContent(
      title: note.title,
      document: document,
      hasAttachment: await _notes.attachmentCount(noteId) > 0,
    );
    if (content) return;
    await trash(noteId);
    _announce(_discards, noteId);
  }

  /// The notes this device threw away for never having been written in.
  ///
  /// Broadcast and without replay, like [copyNotices]: the discard has
  /// already happened and the note is out of the list either way, so a notice
  /// nobody was there to hear is a missed sentence rather than a lost edit.
  Stream<String> get discardedNotes => _discards.stream;

  /// Takes an arriving version rather than letting it be applied, when the
  /// note is one somebody is typing into or one already holding a version.
  /// Says whether it did.
  ///
  /// Both halves of the editor test matter. A session with nothing
  /// outstanding is not a writer — what it shows is what was already
  /// committed — so the version applies and the editor reloads, and a note
  /// being read stays live. A session that owes a snapshot *is* a writer, and
  /// applying underneath it would be undone by the next keystroke
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  ///
  /// **A note already holding a version holds the next one too, open or
  /// not.** The hold outlives its session: the release comes when the
  /// session ends or at the next launch, and nothing waits for either. A
  /// version applied in between would sit in the tables the release copies
  /// the user's text out of, and the release would write the older version
  /// over it. The table answers, not [_heldNotes], which a new process
  /// starts with empty.
  ///
  /// **Deciding and holding commit together.** Apart, a release committing
  /// between them would leave this version held on a note with nothing left
  /// to release it.
  Future<bool> holdIfEditing(
    String noteId,
    Map<String, Object?> payload, {
    String? supersedes,
  }) {
    return _transactor.run(() async {
      if (!await _mustWait(noteId)) return false;
      await _held.hold(
        noteId,
        contentJson: jsonEncode(payload),
        supersedes: supersedes,
      );
      // Before the commit, not after it: an editor closing in between then
      // waits on this transaction rather than missing the hold.
      _heldNotes.add(noteId);
      return true;
    });
  }

  /// Whether a version arriving for [noteId] has to wait: the note holds one
  /// already, or an editor is open on it and owes a snapshot.
  Future<bool> _mustWait(String noteId) async {
    if (await _held.heldFor(noteId) != null) return true;
    if (!_openNotes.contains(noteId)) return false;
    return _gateway.hasPendingSnapshot(RecordKind.note, subject: noteId);
  }

  /// Whether a version is waiting on this note.
  ///
  /// Read by the push path: a note whose account version this device has
  /// deliberately not applied must not push one assembled without it.
  Future<bool> isHolding(String noteId) async =>
      await _held.heldFor(noteId) != null;

  /// Notes that changed underneath an open editor.
  ///
  /// Broadcast and without replay. Only a session listens, and only for its
  /// own note.
  Stream<String> get remoteApplies => _remoteApplies.stream;

  /// Releases every version a session made this device wait on and then
  /// never came back for.
  ///
  /// A process killed with an editor open leaves exactly that: the version
  /// is durable, the session is not. Called once per launch, beside the
  /// snapshots the last process never took.
  ///
  /// **Nothing waits for it**, so sync may pull before it runs, or between
  /// two of its releases. A version arriving for one of these notes is held
  /// too, because the note already holds one ([holdIfEditing]), and what is
  /// released is whatever is held when the release's transaction reads it.
  ///
  /// While [stopWriting] holds, nothing is released: see there.
  Future<void> releaseHeldVersions() {
    final release = _releaseHeldVersions();
    _releasing = release;
    return release.whenComplete(() {
      if (identical(_releasing, release)) _releasing = null;
    });
  }

  Future<void> _releaseHeldVersions() async {
    if (_writingStopped) return;
    for (final held in await _held.all()) {
      if (_writingStopped) return;
      if (_openNotes.contains(held.noteId)) continue;
      final copyAttachments = await _attachmentsForReleaseCopy(held.noteId);
      if (copyAttachments == null) continue;
      await _release(held.noteId, copyAttachments: copyAttachments);
    }
  }

  /// The attachments the copy a release makes will carry, or null when the
  /// note holds no version any more.
  ///
  /// The held version is the note that stays, so a picture it names is
  /// sealed again for the copy and a picture only the local text named moves
  /// to it ([_ownAttachments]).
  ///
  /// **Before the release's transaction, never inside it**, and still right
  /// when a newer version is held in between. A version is written over the
  /// one before it, so a picture the older one did not name can only come
  /// back in a newer one as a blob sealed anew, never at the address the
  /// copy took over.
  ///
  /// **Null means nothing is held now, not that nothing will be** while the
  /// note is open. Once it is not, a note holding nothing cannot come to
  /// hold anything ([_mustWait]).
  Future<List<NoteAttachment>?> _attachmentsForReleaseCopy(
    String noteId,
  ) async {
    final held = await _held.heldFor(noteId);
    if (held == null) return null;
    final staying = NoteSnapshot.fromJson(held.payload).attachments;
    return _ownAttachments(
      await _notes.attachmentsOf(noteId),
      stillNamed: _addressesOf(staying),
    );
  }

  /// Settles a note the account moved on without: the held version becomes
  /// the note, and the text that was on screen becomes a conflict copy.
  ///
  /// **One transaction, and the order inside it is the point.** The local
  /// text lives only in the domain tables — that is what holding the version
  /// preserved — so it has to be copied out before the held version
  /// overwrites them, and the whole thing has to commit together or a crash
  /// in the middle either loses that text or leaves a hold that would make a
  /// second copy at the next launch.
  ///
  /// **The held version is read inside that transaction**, never handed in.
  /// A newer version held between a caller's read and this transaction
  /// replaces the row, and a release acting on the older read would write
  /// that older version and then delete the newer one. A note with nothing
  /// held by then is left alone: no copy, no write, no notice.
  ///
  /// The note's queued rows leave with the copy. They hold the same local
  /// branch, and pushing one would put it straight back over the version the
  /// account settled on.
  ///
  /// The copy carries [copyAttachments], which the caller sealed before this
  /// transaction; the text still comes out of the tables inside it.
  Future<void> _release(
    String noteId, {
    required List<NoteAttachment> copyAttachments,
  }) async {
    String? copyId;
    final released = await _transactor.run(() async {
      final held = await _held.heldFor(noteId);
      if (held == null) return false;
      final local = await snapshot(noteId);
      await _gateway.withdraw(RecordKind.note, subject: noteId);
      if (local != null) {
        copyId = await _writeConflictCopy(
          noteId,
          local,
          attachments: copyAttachments,
          basedOn: held.supersedes,
          cause: NoteCopyCause.editedInTwoPlaces,
        );
      }
      await _writeWholeNote(noteId, NoteSnapshot.fromJson(held.payload));
      await _held.release(noteId);
      return true;
    });
    _heldNotes.remove(noteId);
    if (!released) return;
    final announced = copyId;
    if (announced != null) {
      _announce(_copyNotices, NoteCopyNotice.editedInTwoPlaces(announced));
    }
    if (_openNotes.contains(noteId)) _announce(_remoteApplies, noteId);
  }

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
  /// a version of itself. What says it is a copy is the cause on its record,
  /// which is also what leads to the review of the two sides
  /// (`presentation/conflict_review/`).
  ///
  /// [forked]'s attachments are written as they are handed over: which
  /// pictures the copy takes over and which it has sealed again was decided
  /// before this transaction, by [attachmentsForForkCopy].
  Future<void> keepBoth(
    String noteId,
    NoteSnapshot forked, {
    required String? basedOn,
  }) async {
    final copyId = await _transactor.run(
      () => _writeConflictCopy(
        noteId,
        forked,
        attachments: forked.attachments,
        basedOn: basedOn,
        cause: NoteCopyCause.editedInTwoPlaces,
      ),
    );
    _announce(_copyNotices, NoteCopyNotice.editedInTwoPlaces(copyId));
  }

  /// Settles the notes the account deleted while this device was signed out.
  ///
  /// Every one of them goes: the account has decided, and a note left behind
  /// here is one that exists nowhere else and that nothing would ever correct
  /// again — the versions went with the purge, and the tombstone that
  /// announced it was collected while this device was away
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// **What does not go is an edit this device never delivered.** Pushing one
  /// under its old id would undo the delete, and dropping it would destroy
  /// the only copy of something the user wrote, so every branch handed over
  /// becomes a note of its own, as it is handed over. Which branches are
  /// worth a copy, and the pictures each one carries, were decided before
  /// this transaction (`NoteRecordHandler.prepareDeleted`,
  /// [attachmentsForRestoredCopy]).
  ///
  /// Returns every note it is finished with, which is all of them — the
  /// caller drops what is left. Runs in the caller's transaction for that
  /// reason: a copy that committed without the original going would push the
  /// branch straight back.
  Future<List<String>> resolveDeleted(List<DeletedRecord> deleted) async {
    final copies = <String>[];
    for (final record in deleted) {
      final branch = record.branch;
      if (branch == null) continue;
      final edit = NoteSnapshot.fromJson(branch);
      final copyId = await _writeConflictCopy(
        record.recordId,
        edit,
        attachments: edit.attachments,
        basedOn: record.basedOn,
        cause: NoteCopyCause.deletedElsewhere,
      );
      copies.add(copyId);
    }
    if (copies.isNotEmpty) {
      _announce(_copyNotices, NoteCopyNotice.restoredAfterDeletion(copies));
    }
    return deleted.map((record) => record.recordId).toList(growable: false);
  }

  /// The attachments a copy of [forked] carries beside [noteId], decided
  /// before the transaction [keepBoth] writes it in.
  ///
  /// [noteId]'s own tables are the note that stays: the pull applied the
  /// account's version over them before the outbox gate found the fork. So a
  /// picture that version names is sealed again for the copy, and a picture
  /// only the forked edit named moves to it ([_ownAttachments]).
  Future<List<NoteAttachment>> attachmentsForForkCopy(
    String noteId,
    List<NoteAttachment> forked,
  ) async => _ownAttachments(
    forked,
    stillNamed: _addressesOf(await _notes.attachmentsOf(noteId)),
  );

  /// The attachments a note restored from [edit] carries, decided before the
  /// transaction [resolveDeleted] writes it in: every one sealed again.
  ///
  /// There is no note to take one over from. The note the account deleted
  /// leaves this device in the transaction that writes the copy, and what it
  /// names goes with it.
  Future<List<NoteAttachment>> attachmentsForRestoredCopy(
    List<NoteAttachment> edit,
  ) => _ownAttachments(edit, stillNamed: _addressesOf(edit));

  /// [copied] as a note made out of another note's content carries them: a
  /// blob of its own for each picture a note that stays still names, and
  /// every other picture as it is.
  ///
  /// **One attachment, one note.** A picture in [stillNamed] is sealed again
  /// from the bytes this device holds, so no address is named by two notes
  /// and deleting one picture cannot reach the other. A picture nothing else
  /// names moves to the copy: sealing that one again would leave its blob
  /// named by no note, and cost a second seal and upload
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §4).
  ///
  /// **A picture that cannot be sealed again is left off**, and the copy is
  /// still made: nobody signed in, no bytes on this device, or bytes that do
  /// not open here. The picture is still on the note that stays, and a copy
  /// never waits for a download.
  ///
  /// **Never inside a transaction** ([_requireNoTransaction]). The transaction
  /// that writes the copy writes this list as it is and decides nothing
  /// again.
  Future<List<NoteAttachment>> _ownAttachments(
    List<NoteAttachment> copied, {
    required Set<String> stillNamed,
  }) async {
    _requireNoTransaction();
    final own = <NoteAttachment>[];
    for (final attachment in copied) {
      if (!stillNamed.contains(attachment.ciphertextHash)) {
        own.add(attachment);
        continue;
      }
      final sealed = await _sealedAgain(attachment);
      if (sealed != null) own.add(sealed);
    }
    return own;
  }

  /// [attachment] at an address of its own, or null when this device cannot
  /// seal it again.
  ///
  /// Every null is logged, because a copy going without a picture is worth
  /// finding afterwards: [BlobService.copyHeld] says why it could not, and
  /// nobody being signed in is said here.
  Future<NoteAttachment?> _sealedAgain(NoteAttachment attachment) async {
    final blobs = _blobService();
    if (blobs == null) {
      _logger.info(
        'nobody is signed in to copy an attachment with; the copy goes '
        'without it',
      );
      return null;
    }
    final address = await blobs.copyHeld(attachment.ciphertextHash);
    return address == null ? null : _sameAttachmentAt(attachment, address);
  }

  /// Refuses to seal a picture while a transaction is open: a seal is up to
  /// 10 MiB of work, and the database would wait for all of it.
  void _requireNoTransaction() {
    if (!Transactor.inTransaction) return;
    throw StateError(
      "a copy's attachments were prepared inside a transaction; prepare them "
      'before the transaction that writes the copy '
      '(doc/adr/0014-attachments-as-content-addressed-blobs.md)',
    );
  }

  Set<String> _addressesOf(List<NoteAttachment> attachments) => {
    for (final attachment in attachments) attachment.ciphertextHash,
  };

  NoteAttachment _sameAttachmentAt(NoteAttachment attachment, String address) =>
      NoteAttachment(
        ciphertextHash: address,
        mime: attachment.mime,
        width: attachment.width,
        height: attachment.height,
      );

  /// Writes the copy and queues it, inside the caller's transaction.
  ///
  /// Separate from [keepBoth] because the two callers differ in where the
  /// transaction boundary is: the outbox gate resolves one record and
  /// nothing else, while a closing session has to copy the local text out
  /// *before* the held version overwrites the tables it lives in
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  ///
  /// [attachments] are what the copy names, and the caller decided them
  /// before its transaction ([_ownAttachments]).
  Future<String> _writeConflictCopy(
    String noteId,
    NoteSnapshot forked, {
    required List<NoteAttachment> attachments,
    required String? basedOn,
    required NoteCopyCause cause,
  }) async {
    final copyId = _uuid.v4();
    final copy = NoteSnapshot(
      // The title the user wrote, unchanged. What kind of copy this is rides
      // on the record instead, so the two kinds can be named truthfully and
      // the user's own words are never rewritten
      // (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`).
      title: forked.title,
      pinned: forked.pinned,
      archived: forked.archived,
      labelIds: forked.labelIds,
      createdAt: forked.createdAt,
      // The user's own edit time, not now: this is the version they typed,
      // and the list is ordered by when a note was last written to.
      updatedAt: forked.updatedAt,
      colour: forked.colour,
      trashedAt: forked.trashedAt,
      // At the top, and deliberately not beside the note it forked off. A
      // copy is a note this device made without being asked, so it goes
      // where everything this device makes goes -- which is also the only
      // rule `resolveDeleted` can follow, since the original it would have
      // sat beside is gone.
      rank: await _mintTopRank(),
      // No origin when this device never knew a version of the note to have
      // forked off. The pointer is for a history view to follow, and one
      // that dangles from birth is worse than none.
      forkedFrom: basedOn == null
          ? null
          : ForkOrigin(recordId: noteId, changeId: basedOn),
      copyCause: cause,
      attachments: attachments,
      document: forked.document,
    );
    await _writeWholeNote(copyId, copy);
    await _gateway.markDirty(RecordKind.note, subject: copyId);
    return copyId;
  }

  /// Every unreviewed copy in the account, keyed by each note it marks.
  ///
  /// Both the copy and the note it forked off map to the same mark, so the
  /// review is reachable from either card and opens the same pair either way
  /// (`data/note_repository.dart`).
  Stream<Map<String, NoteCopyMark>> watchCopyMarks() => _notes.watchCopyMarks();

  /// How many live notes would lose their past if every note in [noteIds]
  /// went for good.
  ///
  /// The question every confirmed delete asks first. Pre-fork versions live
  /// once, under the record a copy forked off, and the copy reaches them by
  /// following `forked_from` -- so purging that record destroys versions
  /// nothing else holds, and the app has to say so before it happens
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §4).
  ///
  /// **A dependent going in the same act does not count.** Trashing a note
  /// together with the only copy of it raises nothing: afterwards there is
  /// nothing live left to have lost anything.
  ///
  /// A local read over the notes already on the device. Nothing is pushed and
  /// nothing new is stored -- the original carries no back-pointer, because a
  /// version whose only content is bookkeeping is an edit nobody made (§4
  /// again).
  Future<int> countHistoryDependentsOf(Iterable<String> noteIds) async {
    final deleted = noteIds.toSet();
    if (deleted.isEmpty) return 0;
    final byAncestor = liveDependentsByAncestor(await _notes.forkEdges());
    final losing = <String>{for (final id in deleted) ...?byAncestor[id]};
    return losing.difference(deleted).length;
  }

  /// How many live notes depend on each note's history, and again whenever
  /// that changes.
  ///
  /// What the trash's cards read. The retention window running out is the one
  /// purge nobody is present to be asked about, so the dependency is on the
  /// card while the clock is still running
  /// (`frontend/doc/architecture/trash.md`).
  Stream<Map<String, int>> watchHistoryDependentCounts() =>
      _notes.watchForkEdges().map(
        (edges) => {
          for (final entry in liveDependentsByAncestor(edges).entries)
            entry.key: entry.value.length,
        },
      );

  /// Keeps both notes and stops calling either one a copy.
  ///
  /// The whole of the resolution: nothing about the two notes changes except
  /// that neither is waiting to be reviewed. `forkedFrom` stays exactly where
  /// it is — the copy still came from that record, and a history view still
  /// walks it (`doc/adr/0027-fork-detection-and-resolution.md` §4).
  ///
  /// It is also the one outcome that needs a write of its own. Keep-one
  /// clears the marking by trashing the copy, which is a write that already
  /// happens; here the two notes stay as they are, so there is nothing else
  /// for the mark to be derived from.
  Future<void> keepBothOf(String copyId) =>
      _writeThenQueue(copyId, () => _notes.clearCopyCause(copyId));

  /// Keeps the note the copy forked off, and trashes the copy.
  ///
  /// Through the ordinary trash, so it is undoable for the retention window
  /// and every device converges on it by ordinary sync
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). Restoring the copy
  /// restores the marking with it, because the mark is derived from the copy
  /// being live rather than stored beside it.
  Future<void> keepTheirsOf(String copyId) => trash(copyId);

  /// Puts the copy's content on the note it forked off, then trashes the
  /// copy.
  ///
  /// **The original is the note that survives, in both keep-one outcomes.**
  /// It is the record that owns the shared past — pre-fork versions live
  /// once, under its id — so resolving onto it keeps the survivor's whole
  /// history and leaves no `forkedFrom` dangling because of a user's choice
  /// (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`).
  ///
  /// What moves across is what the user wrote: the title, the document, the
  /// labels, the colour and the two flags. What does not is what identifies
  /// the note — its creation time, its place in the user's order, and its own
  /// provenance. The copy's rank was minted at the top of the account by this
  /// device rather than chosen, and carrying it over would move a note the
  /// user only edited.
  ///
  /// The new version is an ordinary edit and is stamped now, which is what it
  /// is: the user has just decided. It leaves the outbox linearly — this
  /// device holds the original's head — and the trashed copy pushes a version
  /// of itself rather than a competing one of the original.
  ///
  /// **A copy nobody ever opened carries no document**, and [_writeWholeNote]
  /// leaves the original's body alone rather than emptying it — its reading
  /// of an absent document is "a note nobody has opened", not "a note whose
  /// content was cleared". So the rare fork whose local side never had a body
  /// on this device keeps the original's. That is the conservative direction:
  /// the alternative discards text over a field that was never written.
  ///
  /// **The pictures move, and nothing is sealed.** The original takes the
  /// copy's attachments as they are and the copy goes to the trash naming
  /// none, so no address is named by two notes
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §4). That
  /// needs no bytes and nobody signed in, and a copy restored from the trash
  /// comes back without pictures, which are on the note that was kept.
  ///
  /// **A picture only the original had is deleted.** The copy's content
  /// replaces the original's, so such a picture drops off the original and
  /// goes nowhere. Which ones those are is asked once both notes are written,
  /// over both notes' addresses ([_deleteDropped]): by then a picture that
  /// moved is on the original, and one only the original had is on neither.
  ///
  /// Does nothing when either note is gone, which is the same reading the
  /// review's degraded case makes: there is nothing to keep it onto.
  Future<void> keepMineOf(String copyId, {required String originalId}) async {
    await _transactor.run(() async {
      final copy = await snapshot(copyId);
      final original = await snapshot(originalId);
      if (copy == null || original == null) return;
      await _writeWholeNote(originalId, _chosen(copy, over: original));
      await _gateway.markDirty(RecordKind.note, subject: originalId);
      await _writeThenQueue(
        copyId,
        () => _emptyAndTrash(copyId, copy.attachments),
      );
      await _deleteDropped({
        ..._addressesOf(original.attachments),
        ..._addressesOf(copy.attachments),
      });
    });
  }

  /// Takes every picture off the copy and puts it in the trash, and says
  /// whether either changed it. One version of the copy for both.
  Future<bool> _emptyAndTrash(
    String copyId,
    List<NoteAttachment> attachments,
  ) async {
    var changed = false;
    for (final attachment in attachments) {
      if (await _notes.removeAttachment(copyId, attachment.ciphertextHash)) {
        changed = true;
      }
    }
    return await _notes.trash(copyId) || changed;
  }

  /// The original wearing the copy's content: the user's text on the record
  /// that owns the history.
  NoteSnapshot _chosen(NoteSnapshot copy, {required NoteSnapshot over}) {
    return NoteSnapshot(
      title: copy.title,
      pinned: copy.pinned,
      archived: copy.archived,
      labelIds: copy.labelIds,
      // The copy's, with the rest of its content: this is the version the
      // user chose, and its attachments are part of what they chose. They
      // move rather than being shared, which is why the copy lets go of them.
      attachments: copy.attachments,
      document: copy.document,
      createdAt: over.createdAt,
      updatedAt: DateTime.now(),
      colour: copy.colour,
      rank: over.rank,
      // The original is live -- the review offers this only while it is --
      // and keeping the copy's stamp would put the survivor in the trash.
      trashedAt: null,
      // Its own, never the copy's. The original may itself have forked off
      // something, and it is not a copy of the note being resolved into it.
      forkedFrom: over.forkedFrom,
      copyCause: over.copyCause,
    );
  }

  /// Says copies now exist that nobody asked for, so the shell can tell the
  /// user without interrupting them.
  ///
  /// Broadcast and without replay: every cause of one is automatic and
  /// already durable by the time this fires, so a notice nobody was around to
  /// see is a missed notice rather than a lost edit. The copies themselves
  /// are the durable surface (`doc/adr/0027-fork-detection-and-resolution.md`).
  Stream<NoteCopyNotice> get copyNotices => _copyNotices.stream;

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

  /// Notes the account may now drop, for either of the two reasons there
  /// are.
  ///
  /// **Time is the first.** Every device runs the same window against the
  /// same `trashedAt`, which it read out of the same snapshot, so they agree
  /// on what has expired without comparing clocks or coordinating
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). Deletion has
  /// already converged by then; dropping the record only reclaims storage.
  ///
  /// **A user finished with a note is the second**, and it is the one that
  /// does not wait. Both arrive here as record ids and sync cannot tell them
  /// apart, which is the point: what makes a note purgeable is this domain's
  /// business and nobody else's.
  ///
  /// A set, because a requested note whose window has also run out is one
  /// note and one delete.
  Future<List<String>> trashedPastWindow() async {
    final expired = await _trashedUnder(_trashWindow());
    final requested = await _notes.purgeRequests();
    return {...expired, ...requested}.toList(growable: false);
  }

  /// How many trashed notes a window of [window] would already have expired.
  ///
  /// Asked before the trash window is shortened, so the user is told what a
  /// shorter one costs while it is still a question. It is a count of notes
  /// rather than the ids, because that is the whole of what the confirmation
  /// says.
  Future<int> notesDueUnder(Duration window) async =>
      (await _trashedUnder(window)).length;

  Future<List<String>> _trashedUnder(Duration window) {
    final cutoff = DateTime.now().subtract(window);
    return _notes.trashedBefore(cutoff);
  }

  /// Drops every local trace of a note the account has deleted, and deletes
  /// the pictures it named.
  ///
  /// One transaction, so a note cannot lose its row and keep its content.
  /// Nothing is marked dirty: the account has already decided, and a snapshot
  /// of a purged note would resurrect it on the next device to see it.
  ///
  /// **A note leaving the device deletes its blobs**, whichever way it
  /// leaves: a tombstone pulled from another device, a purge this device sent
  /// (delete forever, the trash window), or the rejoin pass. Every device
  /// that forgets the note may queue the same deletes, and a repeat is
  /// harmless (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
  /// The addresses are read before the rows go, and a picture another note
  /// names by then -- one a copy took over -- is not deleted.
  ///
  /// Only queued here. The rejoin pass seals a restored copy's pictures from
  /// these bytes before its transaction opens, and the flush that sends the
  /// deletes comes after it.
  Future<void> forget(String noteId) {
    return _transactor.run(() async {
      final named = _addressesOf(await _notes.attachmentsOf(noteId));
      await _notes.forget(noteId);
      await _documents.forget(noteId);
      await _deleteDropped(named);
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
