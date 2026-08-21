import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_hashtag.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/notes/domain/editor_session.dart';
import '../support/test_services.dart';

/// A version as another device would have pushed it.
String arrivingVersion(String title, String text) {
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
    document: document.toJson(),
  ).encode();
}

void main() {
  late AppDatabase database;
  late SnapshotQueue snapshotQueue;
  late RecordGateway gateway;
  late NoteService noteService;
  late LabelService labelService;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    // Long enough never to fire on its own. Whether a note still owes a
    // snapshot is the condition these tests turn on, so a timer deciding it
    // between two lines would make them mean nothing.
    snapshotQueue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    final services = TestServices(database, snapshotQueue);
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

  group('a version arriving under a live editor', () {
    /// A note the account already has, with nothing outstanding on it -- the
    /// state a session opens into when the user is only reading.
    Future<EditorSession> aSettledNote(String title) async {
      final note = await noteService.createNote();
      await noteService.updateTitle(note.id, title);
      await noteService.flushPending(note.id);
      return EditorSession.open(
        noteId: note.id,
        noteService: noteService,
        labelService: labelService,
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
  });
}
