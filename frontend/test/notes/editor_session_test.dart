import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/domain/held_note_version.dart';
import 'package:keepclone/notes/domain/label_hashtag.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:logging/logging.dart';
import 'package:keepclone/notes/domain/editor_session.dart';
import '../support/test_blobs.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// A version as another device would have pushed it.
String arrivingVersion(
  String title,
  String text, {
  List<NoteAttachment> attachments = const [],
}) {
  final now = DateTime.now();
  final document = Document.blank()..insert([0], [paragraphNode(text: text)]);
  return NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    attachments: attachments,
    document: document.toJson(),
  ).encode();
}

/// The account's attachment pipeline over one stack's blob store, with one
/// thing allowed to happen just before it next seals a picture again.
///
/// It reaches the moment a closing editor is sealing its copy's pictures,
/// which lasts as long as the pictures are large and which no sequence of
/// awaited calls lands in.
class _InterruptedBlobService extends BlobService {
  _InterruptedBlobService(TestServices services)
    : super(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: services.blobStore,
        transport: UnreachableBlobServer(),
      );

  Future<void> Function()? _interruption;

  /// Runs [interruption] once, before the next picture is sealed again.
  void beforeNextCopy(Future<void> Function() interruption) =>
      _interruption = interruption;

  @override
  Future<String?> copyHeld(String ciphertextHash) async {
    final interruption = _interruption;
    _interruption = null;
    if (interruption != null) await interruption();
    return super.copyHeld(ciphertextHash);
  }
}

/// The real transactor, with one thing allowed to happen just before the
/// next transaction opens.
///
/// It reaches the moment between deciding to release a note and the
/// release's own transaction, which no sequence of awaited calls lands in.
class _InterleavingTransactor implements Transactor {
  _InterleavingTransactor(AppDatabase database)
    : _real = DatabaseTransactor(database);

  final Transactor _real;
  Future<void> Function()? _interleaved;

  /// Runs [interleaved] once, before the next transaction that is not nested
  /// in another.
  void beforeNextTransaction(Future<void> Function() interleaved) =>
      _interleaved = interleaved;

  @override
  Future<T> run<T>(Future<T> Function() work) async {
    final interleaved = _interleaved;
    if (interleaved != null && !Transactor.inTransaction) {
      _interleaved = null;
      await interleaved();
    }
    return _real.run(work);
  }
}

/// The real held-version table, with one thing allowed to happen just after
/// the next read of a note's held version, before the reader acts on it.
///
/// It reaches the moment between a hold deciding and writing: a release that
/// commits there is what would leave a version held on a note with nothing
/// left to release it.
class _InterruptedHeldVersions extends HeldNoteVersionRepository {
  _InterruptedHeldVersions(super.db);

  Future<void> Function()? _interruption;

  /// Runs [interruption] once, after the next read.
  ///
  /// In the zone this is called from rather than the reader's, so that a
  /// transaction the reader is inside is not the interruption's too.
  void afterNextRead(Future<void> Function() interruption) =>
      _interruption = Zone.current.bindCallback(interruption);

  @override
  Future<HeldNoteVersion?> heldFor(String noteId) async {
    final held = await super.heldFor(noteId);
    final interruption = _interruption;
    _interruption = null;
    if (interruption != null) await interruption();
    return held;
  }
}

void main() {
  late AppDatabase database;
  late SnapshotQueue snapshotQueue;
  late TestServices services;
  late RecordGateway gateway;
  late NoteService noteService;
  late LabelService labelService;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    // Long enough never to fire on its own. Whether a note still owes a
    // snapshot is the condition these tests turn on, so a timer deciding it
    // between two lines would make them mean nothing.
    snapshotQueue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, snapshotQueue);
    gateway = services.gateway;
    noteService = services.notes;
    labelService = services.labels;
  });

  tearDown(() async {
    // `EditorSession.dispose()` fires its final flush without awaiting it,
    // so the queue has to be allowed to settle before the database goes
    // away -- otherwise that write lands on a closed connection.
    snapshotQueue.dispose();
    await pumpEventQueue();
    await database.close();
  });

  test('open() loads a fresh document with one empty paragraph for a brand '
      'new note', () async {
    final note = await noteService.createNote();
    final session = await EditorSession.open(
      noteId: note.id,
      noteService: noteService,
      labelService: labelService,
    );
    addTearDown(session.dispose);

    // Seeded with one empty paragraph (not zero nodes) so there is
    // somewhere for a cursor to go; otherwise a brand new note has no
    // node to tap into and is effectively uneditable.
    check(session.editorState.document.root.children).length.equals(1);
    check(session.canUndo).isFalse();
    check(session.canRedo).isFalse();
  });

  test(
    'applying a transaction persists the document and queues a change',
    () async {
      final note = await noteService.createNote();
      final session = await EditorSession.open(
        noteId: note.id,
        noteService: noteService,
        labelService: labelService,
      );
      addTearDown(session.dispose);

      final editorState = session.editorState;
      final transaction = editorState.transaction
        ..insertNode([0], paragraphNode(text: 'hello'));
      await editorState.apply(transaction);

      final storedJson = await noteService.loadDocumentJson(note.id);
      check(storedJson).isNotNull().contains('hello');
      check(session.canUndo).isTrue();

      await noteService.flushPending(note.id);
      final queued = await database.select(database.recordSnapshots).get();
      check(queued).isNotEmpty();
    },
  );

  group('completing a #label', () {
    /// A session whose body reads [text], with the hashtag the picker would
    /// have found in it.
    Future<(EditorSession, LocatedHashtag)> sessionSaying(String text) async {
      final note = await noteService.createNote();
      final session = await EditorSession.open(
        noteId: note.id,
        noteService: noteService,
        labelService: labelService,
      );
      addTearDown(session.dispose);

      final editorState = session.editorState;
      final transaction = editorState.transaction
        ..insertNode([0], paragraphNode(text: text));
      await editorState.apply(transaction);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: text.length),
      );

      final located = hashtagUnderCaret(editorState);
      check(located).isNotNull();
      return (session, located!);
    }

    String bodyOf(EditorSession session) =>
        session.editorState.getNodeAtPath([0])!.delta!.toPlainText();

    test('spells the hashtag out and attaches the label', () async {
      final (session, located) = await sessionSaying('buy milk #wo');

      await session.completeHashtag(located, 'Work');
      // The session is shown its own writes by the database rather than
      // patching what it just sent, so the chip arrives a turn later.
      await pumpEventQueue();

      check(bodyOf(session)).equals('buy milk #Work');
      check(session.labels.map((label) => label.name)).deepEquals(['Work']);
    });

    test('a name nothing answers to yet becomes a label', () async {
      final (session, located) = await sessionSaying('#brandnew');

      await session.completeHashtag(located, 'brandnew');

      final created = await labelService.index();
      check(created.findByName('brandnew')).isNotNull();
    });

    test('completing from mid-token keeps the tail', () async {
      final note = await noteService.createNote();
      final session = await EditorSession.open(
        noteId: note.id,
        noteService: noteService,
        labelService: labelService,
      );
      addTearDown(session.dispose);

      final editorState = session.editorState;
      final transaction = editorState.transaction
        ..insertNode([0], paragraphNode(text: '#woing'));
      await editorState.apply(transaction);
      // The caret sits after "wo", so that is what was being chosen from.
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 3),
      );

      await session.completeHashtag(hashtagUnderCaret(editorState)!, 'Work');

      check(bodyOf(session)).equals('#Working');
    });

    test('a hashtag that is no longer there is left alone', () async {
      // The card outlives the frame that opened it. Completing text that
      // has since changed would corrupt the note to no purpose, so it is
      // refused rather than applied at the same offsets.
      final (session, located) = await sessionSaying('#wo');

      final editorState = session.editorState;
      final node = editorState.getNodeAtPath([0])!;
      final rewrite = editorState.transaction
        ..replaceText(node, 0, 3, 'nothing like it');
      await editorState.apply(rewrite);

      await session.completeHashtag(located, 'Work');
      await pumpEventQueue();

      check(bodyOf(session)).equals('nothing like it');
      check(session.labels).isEmpty();
    });
  });

  test('togglePinned updates the note and notifies listeners', () async {
    final note = await noteService.createNote();
    final session = await EditorSession.open(
      noteId: note.id,
      noteService: noteService,
      labelService: labelService,
    );
    addTearDown(session.dispose);

    var notified = false;
    session.addListener(() => notified = true);
    await session.togglePinned();
    // The write is awaited; being shown it is what takes a turn of the event
    // loop, because the session hears about it from the database.
    await pumpEventQueue();

    check(session.note.pinned).isTrue();
    check(notified).isTrue();
  });

  group('the session shows the stored note, never a copy of its own', () {
    Future<EditorSession> anOpenEditor(String noteId) => EditorSession.open(
      noteId: noteId,
      noteService: noteService,
      labelService: labelService,
    );

    test('a toggle leaves the session equal to the row it wrote', () async {
      // `updatedAt` is the field this used to get wrong -- the toggles left
      // the session's copy at the value it loaded, in the field the notes
      // list sorts by.
      final note = await noteService.createNote();
      final session = await anOpenEditor(note.id);
      addTearDown(session.dispose);

      await session.togglePinned();
      await pumpEventQueue();

      final stored = await noteService.getNote(note.id);
      check(session.note.pinned).isTrue();
      check(stored).isNotNull().equals(session.note);
    });

    test(
      'a title change is stamped by the store, not by the session',
      () async {
        // The other half of the same defect: `updateTitle` invented a
        // `DateTime.now()` of its own, which was never the one the row got.
        final note = await noteService.createNote();
        final session = await anOpenEditor(note.id);
        addTearDown(session.dispose);

        await session.updateTitle('Groceries');
        await pumpEventQueue();

        final stored = await noteService.getNote(note.id);
        check(session.note.title).equals('Groceries');
        check(stored).isNotNull().equals(session.note);
      },
    );

    test('an edit made outside the editor reaches it', () async {
      final note = await noteService.createNote();
      final session = await anOpenEditor(note.id);
      addTearDown(session.dispose);

      await noteService.togglePinned(note.id);
      await pumpEventQueue();

      check(session.note.pinned).isTrue();
    });

    test('a label attached elsewhere shows up as a chip', () async {
      // What the labels screen does while the editor waits behind it. The
      // session used to see this only because the screen remembered to ask.
      final note = await noteService.createNote();
      final session = await anOpenEditor(note.id);
      addTearDown(session.dispose);

      final labelId = await labelService.idForName('work');
      await noteService.addLabel(noteId: note.id, labelId: labelId);
      await pumpEventQueue();

      check(session.labels.map((label) => label.name)).deepEquals(['work']);
    });

    test('a label the session attaches shows up as a chip', () async {
      final note = await noteService.createNote();
      final session = await anOpenEditor(note.id);
      addTearDown(session.dispose);

      await session.addLabelNamed('work');
      await pumpEventQueue();

      check(session.note.labelIds).length.equals(1);
      check(session.labels.map((label) => label.name)).deepEquals(['work']);
    });

    test('a label renamed elsewhere renames the chip', () async {
      final note = await noteService.createNote();
      final session = await anOpenEditor(note.id);
      addTearDown(session.dispose);
      await session.addLabelNamed('erands');
      await pumpEventQueue();

      final labelId = await labelService.idForName('erands');
      await labelService.rename(id: labelId, name: 'errands');
      await pumpEventQueue();

      check(session.labels.map((label) => label.name)).deepEquals(['errands']);
    });
  });

  test('dispose() flushes any pending buffered document change', () async {
    final note = await noteService.createNote();
    final session = await EditorSession.open(
      noteId: note.id,
      noteService: noteService,
      labelService: labelService,
    );

    final editorState = session.editorState;
    final transaction = editorState.transaction
      ..insertNode([0], paragraphNode(text: 'hello'));
    await editorState.apply(transaction);

    session.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    final queued = await database.select(database.recordSnapshots).get();
    check(queued).isNotEmpty();
  });

  group('a closed editor still settling, as signing out waits for it', () {
    /// A note the account already has, open, with a write still running that
    /// the close waits for, and closed.
    Future<(String, Completer<void>)> aClosedEditorStillWriting() async {
      final note = await noteService.createNote();
      await noteService.flushPending(note.id);
      await database.delete(database.recordSnapshots).go();
      final session = await EditorSession.open(
        noteId: note.id,
        noteService: noteService,
        labelService: labelService,
      );
      final writing = Completer<void>();
      session.settleBehind(
        writing.future.then((_) => noteService.updateTitle(note.id, 'late')),
      );
      session.dispose();
      return (note.id, writing);
    }

    test('settling does not complete before the writes it waits for and the '
        'end of the session have, and then the snapshot is queued', () async {
      final (noteId, writing) = await aClosedEditorStillWriting();
      var settled = false;
      final settling = noteService.settleSessions().then((_) => settled = true);
      await pumpEventQueue();
      check(settled).isFalse();

      writing.complete();
      await settling;

      final queued = await database.select(database.recordSnapshots).get();
      check(queued.map((row) => row.recordId)).deepEquals([noteId]);
      check(
        await noteService.getNote(noteId),
      ).isNotNull().has((it) => it.title, 'title').equals('late');
    });

    test('stopping waits for it the same way', () async {
      final (noteId, writing) = await aClosedEditorStillWriting();
      var stopped = false;
      final stopping = noteService.stopWriting().then((_) => stopped = true);
      await pumpEventQueue();
      check(stopped).isFalse();

      writing.complete();
      await stopping;

      check(
        await noteService.getNote(noteId),
      ).isNotNull().has((it) => it.title, 'title').equals('late');
      noteService.resumeWriting();
    });

    test('with nothing settling, both complete at once', () async {
      await noteService.settleSessions();
      await noteService.stopWriting();
      noteService.resumeWriting();
    });

    test('a settle that fails is logged, and fails nobody waiting for '
        'it', () async {
      final logged = <LogRecord>[];
      final records = Logger.root.onRecord
          .where((record) => record.level == Level.SEVERE)
          .listen(logged.add);
      addTearDown(records.cancel);

      unawaited(
        noteService.trackSettle(Future<void>.error(StateError('no handler'))),
      );
      await noteService.settleSessions();

      check(logged).length.equals(1);
    });
  });

  group('a version arriving under a live editor', () {
    /// A note the account already has, with nothing outstanding on it -- the
    /// state a session opens into when the user is only reading.
    ///
    /// Opened [on] the services given, or on the ones every test here shares.
    Future<EditorSession> aSettledNote(String title, {TestServices? on}) async {
      final notes = on?.notes ?? noteService;
      final note = await notes.createNote();
      await notes.updateTitle(note.id, title);
      await notes.flushPending(note.id);
      return EditorSession.open(
        noteId: note.id,
        noteService: notes,
        labelService: on?.labels ?? labelService,
      );
    }

    Future<void> type(EditorSession session, String text) async {
      final transaction = session.editorState.transaction
        ..insertNode([0], paragraphNode(text: text));
      await session.editorState.apply(transaction);
      // `_onTransaction` persists without being awaited, and the note is not
      // owed a snapshot until it has.
      await pumpEventQueue();
    }

    String documentOf(EditorSession session) =>
        session.editorState.document.toJson().toString();

    /// The copies this device kept without asking, by the title they carry.
    ///
    /// The cause on the record is the handle, not the title: a copy's title
    /// is the user's own text, unchanged, so it no longer tells a copy from
    /// the note it forked off
    /// (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`).
    Future<List<NoteRow>> copiesTitled(String title) =>
        (database.select(database.notes)
              ..where((t) => t.title.equals(title))
              ..where((t) => t.copyCause.isNotNull()))
            .get();

    /// A note titled "shared" whose editor took a version while it still
    /// owed a snapshot of "my text" -- and was never closed, which is what a
    /// process killed with the editor open leaves.
    Future<String> aNoteHoldingAVersion({String? supersedes}) async {
      final session = await aSettledNote('shared');
      addTearDown(session.dispose);
      await type(session, 'my text');
      await gateway.receive(
        session.note.id,
        arrivingVersion('from the laptop', 'their text'),
        supersedes: supersedes,
      );
      return session.note.id;
    }

    /// A second stack over the same database, which is what a relaunch is.
    TestServices relaunch({
      Transactor? transactor,
      HeldNoteVersionRepository? heldVersions,
      BlobService? Function()? blobService,
    }) {
      final queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
      addTearDown(queue.dispose);
      return TestServices(
        database,
        queue,
        transactor: transactor,
        heldVersions: heldVersions,
        blobService: blobService,
      );
    }

    test('is shown when the editor has nothing outstanding', () async {
      // A note you are reading stays live, as it does in Keep. Nothing of
      // the user's is at stake: what the editor holds is what was committed.
      final session = await aSettledNote('shared');
      addTearDown(session.dispose);

      await gateway.receive(
        session.note.id,
        arrivingVersion('from the laptop', 'their text'),
      );
      await pumpEventQueue();

      check(session.note.title).equals('from the laptop');
      check(documentOf(session)).contains('their text');
    });

    test('waits while the editor still owes a snapshot', () async {
      // A live session is a writer: applying underneath it would be undone
      // by the next keystroke, and reloading would delete text under a
      // cursor.
      final session = await aSettledNote('shared');
      addTearDown(session.dispose);
      await type(session, 'my text');

      await gateway.receive(
        session.note.id,
        arrivingVersion('from the laptop', 'their text'),
      );
      await pumpEventQueue();

      check(session.note.title).equals('shared');
      check(documentOf(session)).contains('my text');
      final stored = await noteService.getNote(session.note.id);
      check(stored).isNotNull().has((n) => n.title, 'title').equals('shared');
      check(await noteService.isHolding(session.note.id)).isTrue();
    });

    test('freezes what the note owes until the editor closes', () async {
      // A snapshot assembled without a version this device has and chose to
      // wait on would overwrite it on the way out.
      final session = await aSettledNote('shared');
      addTearDown(session.dispose);
      await type(session, 'my text');
      await gateway.receive(
        session.note.id,
        arrivingVersion('from the laptop', 'their text'),
      );

      check(await gateway.isFrozen(RecordKind.note, session.note.id)).isTrue();
    });

    test('is superseded by a later version of the same note', () async {
      // A note is a whole snapshot, so the newest held version says
      // everything the ones before it said.
      final session = await aSettledNote('shared');
      addTearDown(session.dispose);
      await type(session, 'my text');

      await gateway.receive(
        session.note.id,
        arrivingVersion('first', 'their first'),
      );
      await gateway.receive(
        session.note.id,
        arrivingVersion('second', 'their second'),
      );
      await pumpEventQueue();

      check(
        await database.select(database.heldNoteVersions).get(),
      ).length.equals(1);
    });

    test('becomes the note when the editor closes, and keeps both', () async {
      final session = await aSettledNote('shared');
      await type(session, 'my text');
      await gateway.receive(
        session.note.id,
        arrivingVersion('from the laptop', 'their text'),
      );
      final noteId = session.note.id;

      session.dispose();
      await pumpEventQueue();

      // The account's version stands as the note...
      final settled = await noteService.getNote(noteId);
      check(
        settled,
      ).isNotNull().has((n) => n.title, 'title').equals('from the laptop');
      // ...and what was on screen is a note of its own, under the title the
      // user wrote and marked as a conflict on the record.
      final copies = await copiesTitled('shared');
      check(copies).length.equals(1);
      check(copies.single.copyCause).equals('edited_in_two_places');
      final copyDocument = await noteService.loadDocumentJson(copies.single.id);
      check(copyDocument).isNotNull().contains('my text');
      check(await noteService.isHolding(noteId)).isFalse();
    });

    test('leaves nothing queued that would push the local text back', () async {
      final session = await aSettledNote('shared');
      await type(session, 'my text');
      await gateway.receive(
        session.note.id,
        arrivingVersion('from the laptop', 'their text'),
      );
      final noteId = session.note.id;

      session.dispose();
      await pumpEventQueue();

      // Nothing outstanding under the note's own id, in either table...
      final queued = await database.select(database.recordSnapshots).get();
      check(queued.where((row) => row.recordId == noteId)).isEmpty();
      final scheduled = await database
          .select(database.scheduledSnapshots)
          .get();
      check(scheduled.where((row) => row.recordId == noteId)).isEmpty();
      // ...and the copy owes one, which is where that text went.
      check(scheduled.where((row) => row.recordId != noteId)).length.equals(1);
    });

    test(
      'is released at the next launch when the process died first',
      () async {
        // A killed process leaves the version durable and the session not.
        final session = await aSettledNote('shared');
        addTearDown(session.dispose);
        await type(session, 'my text');
        await gateway.receive(
          session.note.id,
          arrivingVersion('from the laptop', 'their text'),
        );
        final noteId = session.note.id;

        // A second stack over the same database, which is what a relaunch is.
        final relaunchedQueue = SnapshotQueue(
          database,
          debounce: const Duration(hours: 1),
        );
        addTearDown(relaunchedQueue.dispose);
        final relaunched = TestServices(database, relaunchedQueue);
        await relaunched.notes.releaseHeldVersions();

        final settled = await relaunched.notes.getNote(noteId);
        check(
          settled,
        ).isNotNull().has((n) => n.title, 'title').equals('from the laptop');
        check(await copiesTitled('shared')).length.equals(1);
      },
    );

    test('still waits after a relaunch, while the note holds one', () async {
      // Nothing waits for the launch release, so sync can pull first. With
      // no editor open, applying would put the newer version in the tables
      // the release copies the user's text out of.
      final noteId = await aNoteHoldingAVersion();
      final relaunched = relaunch();

      await relaunched.gateway.receive(
        noteId,
        arrivingVersion('second', 'their second'),
      );

      final stored = await relaunched.notes.getNote(noteId);
      check(stored).isNotNull().has((n) => n.title, 'title').equals('shared');
      check(
        await relaunched.notes.loadDocumentJson(noteId),
      ).isNotNull().contains('my text');
      check(await relaunched.notes.isHolding(noteId)).isTrue();
    });

    test('is kept by the launch release when sync pulls it first', () async {
      final noteId = await aNoteHoldingAVersion();
      final relaunched = relaunch();
      await relaunched.gateway.receive(
        noteId,
        arrivingVersion('second', 'their second'),
      );

      await relaunched.notes.releaseHeldVersions();

      final settled = await relaunched.notes.getNote(noteId);
      check(settled).isNotNull().has((n) => n.title, 'title').equals('second');
      check(
        await relaunched.notes.loadDocumentJson(noteId),
      ).isNotNull().contains('their second');
      final copies = await copiesTitled('shared');
      check(copies).length.equals(1);
      check(
        await relaunched.notes.loadDocumentJson(copies.single.id),
      ).isNotNull().contains('my text');
      check(await relaunched.notes.isHolding(noteId)).isFalse();
    });

    test(
      'keeps what the local text forked off when it replaces a held one',
      () async {
        // The newer version says more about the account, and nothing more
        // about where the user's text came from.
        final noteId = await aNoteHoldingAVersion(supersedes: 'change-opened');
        final relaunched = relaunch();

        await relaunched.gateway.receive(
          noteId,
          arrivingVersion('second', 'their second'),
          supersedes: 'change-from-the-laptop',
        );

        final held = await database
            .select(database.heldNoteVersions)
            .getSingle();
        check(held.contentJson).contains('their second');
        check(held.supersedes).equals('change-opened');
      },
    );

    test('is not released while signing out has stopped the service, and is '
        'again once it resumes', () async {
      final noteId = await aNoteHoldingAVersion();
      final relaunched = relaunch();

      await relaunched.notes.stopWriting();
      await relaunched.notes.releaseHeldVersions();
      check(await relaunched.notes.isHolding(noteId)).isTrue();

      relaunched.notes.resumeWriting();
      await relaunched.notes.releaseHeldVersions();
      check(await relaunched.notes.isHolding(noteId)).isFalse();
    });

    test('is still released after closed editors were only settled', () async {
      final noteId = await aNoteHoldingAVersion();
      final relaunched = relaunch();

      await relaunched.notes.settleSessions();
      await relaunched.notes.releaseHeldVersions();

      check(await relaunched.notes.isHolding(noteId)).isFalse();
    });

    test('a launch release under way when writing stops releases the note it '
        'is on and no other, and the stop waits for it', () async {
      final first = await aNoteHoldingAVersion();
      final second = await aNoteHoldingAVersion();
      final transactor = _InterleavingTransactor(database);
      final relaunched = relaunch(transactor: transactor);
      late Future<void> stopping;
      var stopped = false;
      transactor.beforeNextTransaction(() async {
        stopping = relaunched.notes.stopWriting().then((_) => stopped = true);
        await pumpEventQueue();
        check(stopped).isFalse();
      });

      await relaunched.notes.releaseHeldVersions();
      await stopping;

      final holding = [
        await relaunched.notes.isHolding(first),
        await relaunched.notes.isHolding(second),
      ];
      check(holding.where((it) => it)).length.equals(1);
    });

    test(
      'is kept by a launch release that had already decided to run',
      () async {
        // The release is decided from one read of the table and acts in a
        // transaction after it. A version held in between replaces the row,
        // so a release acting on what it read first would write the older
        // version and delete the newer one.
        final noteId = await aNoteHoldingAVersion();
        final transactor = _InterleavingTransactor(database);
        final relaunched = relaunch(transactor: transactor);
        transactor.beforeNextTransaction(() async {
          await relaunched.gateway.receive(
            noteId,
            arrivingVersion('second', 'their second'),
          );
        });

        await relaunched.notes.releaseHeldVersions();

        final settled = await relaunched.notes.getNote(noteId);
        check(
          settled,
        ).isNotNull().has((n) => n.title, 'title').equals('second');
        final copies = await copiesTitled('shared');
        check(copies).length.equals(1);
        check(
          await relaunched.notes.loadDocumentJson(copies.single.id),
        ).isNotNull().contains('my text');
        check(await relaunched.notes.isHolding(noteId)).isFalse();
      },
    );

    test(
      'is kept by a closing editor that had already decided to release',
      () async {
        // The same moment in the other release: the session is over, so the
        // note is no longer open, and its release has not run yet.
        final queue = SnapshotQueue(
          database,
          debounce: const Duration(hours: 1),
        );
        addTearDown(queue.dispose);
        final transactor = _InterleavingTransactor(database);
        final services = TestServices(database, queue, transactor: transactor);
        final session = await aSettledNote('shared', on: services);
        await type(session, 'my text');
        final noteId = session.note.id;
        await services.gateway.receive(
          noteId,
          arrivingVersion('from the laptop', 'their text'),
        );
        transactor.beforeNextTransaction(() async {
          await services.gateway.receive(
            noteId,
            arrivingVersion('second', 'their second'),
          );
        });

        session.dispose();
        await pumpEventQueue();

        final settled = await services.notes.getNote(noteId);
        check(
          settled,
        ).isNotNull().has((n) => n.title, 'title').equals('second');
        final copies = await copiesTitled('shared');
        check(copies).length.equals(1);
        check(
          await services.notes.loadDocumentJson(copies.single.id),
        ).isNotNull().contains('my text');
        check(await services.notes.isHolding(noteId)).isFalse();
      },
    );

    test('is never left held on a note whose release has committed', () async {
      // Deciding to hold and writing the hold commit together. Apart, a
      // release committing between them would find the older version, and
      // the newer one would be held on a note with nothing left to release:
      // frozen until the next launch, which would then copy the account's
      // own version and say it kept the user's text.
      final noteId = await aNoteHoldingAVersion();
      final heldVersions = _InterruptedHeldVersions(database);
      final relaunched = relaunch(heldVersions: heldVersions);
      late Future<void> release;
      heldVersions.afterNextRead(() {
        release = relaunched.notes.releaseHeldVersions();
        // As far as it can get: all the way, unless something holds it back.
        return pumpEventQueue();
      });

      await relaunched.gateway.receive(
        noteId,
        arrivingVersion('second', 'their second'),
      );
      await release;

      check(await relaunched.notes.isHolding(noteId)).isFalse();
      final settled = await relaunched.notes.getNote(noteId);
      check(settled).isNotNull().has((n) => n.title, 'title').equals('second');
      check(await copiesTitled('shared')).length.equals(1);
    });

    group('with pictures on the note', () {
      List<int> pictureBytes(int seed) =>
          List<int>.generate(256, (i) => (i * 7 + seed) % 256);

      /// A picture sealed on the device [on] runs, so its bytes are there.
      Future<NoteAttachment> aPictureHeldHere(
        int seed, {
        TestServices? on,
      }) async => NoteAttachment(
        ciphertextHash: await (on ?? services).blobService.attach(
          pictureBytes(seed),
        ),
        mime: 'image/png',
        width: 40 + seed,
        height: 30,
      );

      /// A note titled "shared" that already names [kept], opened, typed
      /// into, given [added], and holding a version that names [kept] too.
      Future<EditorSession> aSessionHoldingAVersion({
        required NoteAttachment kept,
        required NoteAttachment added,
        TestServices? on,
      }) async {
        final stack = on ?? services;
        final session = await aSettledNote('shared', on: stack);
        await stack.notes.attach(session.note.id, kept);
        await stack.notes.flushPending(session.note.id);
        await type(session, 'my text');
        await stack.notes.attach(session.note.id, added);
        await stack.gateway.receive(
          session.note.id,
          arrivingVersion('from the laptop', 'their text', attachments: [kept]),
        );
        return session;
      }

      Future<List<NoteAttachment>> attachmentsOf(String noteId) async =>
          (await noteService.snapshot(noteId))!.attachments;

      test('a closing editor gives the copy its own blob for what the held '
          'version names, and hands it the rest', () async {
        final kept = await aPictureHeldHere(1);
        final added = await aPictureHeldHere(2);
        final session = await aSessionHoldingAVersion(kept: kept, added: added);
        final noteId = session.note.id;

        session.dispose();
        await pumpEventQueue();

        check(await attachmentsOf(noteId)).deepEquals([kept]);
        final copy = await attachmentsOf(
          (await copiesTitled('shared')).single.id,
        );
        check(copy).length.equals(2);
        check(
          copy.first.ciphertextHash,
        ).not((it) => it.equals(kept.ciphertextHash));
        check(
          await services.blobService.open(copy.first.ciphertextHash),
        ).deepEquals(pictureBytes(1));
        check(copy.last).equals(added);
        check(await addressesNamedByTwoNotes(database)).isEmpty();
      });

      test('the launch release does the same', () async {
        final kept = await aPictureHeldHere(1);
        final added = await aPictureHeldHere(2);
        final session = await aSessionHoldingAVersion(kept: kept, added: added);
        addTearDown(session.dispose);
        final noteId = session.note.id;
        // The same blob files as the process that died, as a relaunch has.
        final relaunched = relaunch(blobService: () => services.blobService);

        await relaunched.notes.releaseHeldVersions();

        check(await attachmentsOf(noteId)).deepEquals([kept]);
        final copy = await attachmentsOf(
          (await copiesTitled('shared')).single.id,
        );
        check(copy).length.equals(2);
        check(
          copy.first.ciphertextHash,
        ).not((it) => it.equals(kept.ciphertextHash));
        check(copy.last).equals(added);
        check(await addressesNamedByTwoNotes(database)).isEmpty();
      });

      test('with nobody signed in, the copy keeps only what the held version '
          'does not name', () async {
        final queue = SnapshotQueue(
          database,
          debounce: const Duration(hours: 1),
        );
        addTearDown(queue.dispose);
        final signedOut = TestServices(
          database,
          queue,
          blobService: () => null,
        );
        final kept = await aPictureHeldHere(1, on: signedOut);
        final added = await aPictureHeldHere(2, on: signedOut);
        final session = await aSessionHoldingAVersion(
          kept: kept,
          added: added,
          on: signedOut,
        );
        final noteId = session.note.id;

        session.dispose();
        await pumpEventQueue();

        check(await attachmentsOf(noteId)).deepEquals([kept]);
        check(
          await attachmentsOf((await copiesTitled('shared')).single.id),
        ).deepEquals([added]);
      });

      test('a version arriving while a closing editor seals is held, and is '
          'the one released', () async {
        final queue = SnapshotQueue(
          database,
          debounce: const Duration(hours: 1),
        );
        addTearDown(queue.dispose);
        late final _InterruptedBlobService blobs;
        final stack = TestServices(database, queue, blobService: () => blobs);
        blobs = _InterruptedBlobService(stack);
        final kept = await aPictureHeldHere(1, on: stack);
        final added = await aPictureHeldHere(2, on: stack);
        final session = await aSessionHoldingAVersion(
          kept: kept,
          added: added,
          on: stack,
        );
        final noteId = session.note.id;
        String? titleWhileSealing;
        blobs.beforeNextCopy(() async {
          await stack.gateway.receive(
            noteId,
            arrivingVersion('second', 'their second', attachments: [kept]),
          );
          titleWhileSealing = (await stack.notes.getNote(noteId))?.title;
        });

        session.dispose();
        await pumpEventQueue();

        check(titleWhileSealing).equals('shared');
        final settled = await stack.notes.getNote(noteId);
        check(
          settled,
        ).isNotNull().has((n) => n.title, 'title').equals('second');
        final copies = await copiesTitled('shared');
        check(copies).length.equals(1);
        check(
          await stack.notes.loadDocumentJson(copies.single.id),
        ).isNotNull().contains('my text');
        check(await stack.notes.isHolding(noteId)).isFalse();
        check(await addressesNamedByTwoNotes(database)).isEmpty();
      });
    });
  });
}
