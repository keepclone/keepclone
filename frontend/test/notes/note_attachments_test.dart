import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_copy_cause.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/notes/presentation/conflict_review/conflict_review_cubit.dart';
import 'package:keepclone/notes/presentation/conflict_review/conflict_review_state.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_payload.dart';

import '../support/test_blobs.dart';
import '../support/test_services.dart';

const _photo = NoteAttachment(
  ciphertextHash:
      'a3f1b2c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f80',
  mime: 'image/jpeg',
  width: 3024,
  height: 4032,
);

const _drawing = NoteAttachment(
  ciphertextHash:
      'b4e2c3d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f8091',
  mime: 'image/png',
  width: 800,
  height: 600,
);

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late NoteService service;
  late LabelService labels;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    services = TestServices(database, queue);
    service = services.notes;
    labels = services.labels;
  });

  tearDown(() {
    queue.dispose();
    return database.close();
  });

  Future<NoteSnapshot> snapshotOf(String noteId) async =>
      (await service.snapshot(noteId))!;

  Future<List<String>> queuedDeletes() => services.blobStore.queuedDeletes();

  Future<NoteSnapshot> latestQueued() async {
    final rows = await database.select(database.recordSnapshots).get();
    return NoteSnapshot.fromJson(
      RecordPayload.decode(rows.last.contentJson).json,
    );
  }

  group('attaching and detaching', () {
    test('a note holds what was attached to it', () async {
      final note = await service.createNote();

      await service.attach(note.id, _photo);

      check(await snapshotOf(note.id)).has((s) => s.attachments, 'attachments')
        ..deepEquals([_photo])
        ..single.has((a) => a.width, 'width').equals(3024);
    });

    test('two attachments keep the order they were added in', () async {
      final note = await service.createNote();

      await service.attach(note.id, _photo);
      await service.attach(note.id, _drawing);

      check(
        (await snapshotOf(note.id)).attachments,
      ).deepEquals([_photo, _drawing]);
    });

    test('attaching the same blob twice adds one reference', () async {
      final note = await service.createNote();

      await service.attach(note.id, _photo);
      await service.attach(note.id, _photo);

      check((await snapshotOf(note.id)).attachments).deepEquals([_photo]);
    });

    test(
      'detaching removes the reference and keeps the rest in order',
      () async {
        final note = await service.createNote();
        await service.attach(note.id, _photo);
        await service.attach(note.id, _drawing);

        await service.detach(note.id, _photo.ciphertextHash);

        check((await snapshotOf(note.id)).attachments).deepEquals([_drawing]);
      },
    );

    test('and the one left can be joined by another, at the end', () async {
      // The positions are renumbered on a detach, so the next append lands
      // after what is there rather than on top of it.
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      await service.attach(note.id, _drawing);
      await service.detach(note.id, _photo.ciphertextHash);

      await service.attach(note.id, _photo);

      check(
        (await snapshotOf(note.id)).attachments,
      ).deepEquals([_drawing, _photo]);
    });

    test('detaching deletes the blob: its delete is owed and its row is '
        'gone, and the bytes wait for the flush', () async {
      final note = await service.createNote();
      await services.blobStore.storeAttached(
        ciphertextHash: _photo.ciphertextHash,
        bytes: const [1, 2, 3],
      );
      await service.attach(note.id, _photo);

      await service.detach(note.id, _photo.ciphertextHash);

      check(await queuedDeletes()).deepEquals([_photo.ciphertextHash]);
      check(await services.blobStore.pendingUploads()).isEmpty();
      // Nothing is removed or sent inside the transaction.
      check(
        await services.blobStore.bytesOf(_photo.ciphertextHash),
      ).isNotNull().deepEquals(const [1, 2, 3]);
    });

    test('detaching what the note never held changes nothing', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.detach(note.id, _drawing.ciphertextHash);
      await pumpEventQueue();

      check((await snapshotOf(note.id)).attachments).deepEquals([_photo]);
      check(await database.select(database.recordSnapshots).get()).isEmpty();
      check(await queuedDeletes()).isEmpty();
    });

    test('attaching owes the account a version of the note', () async {
      final note = await service.createNote();
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.attach(note.id, _photo);
      await pumpEventQueue();

      check((await latestQueued()).attachments).deepEquals([_photo]);
    });
  });

  group('the record', () {
    test('carries the entries into another device copy', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      await service.attach(note.id, _drawing);
      final sent = await snapshotOf(note.id);

      // The round trip a sibling makes: encode, decode, apply.
      final arrived = NoteSnapshot.fromJson(
        RecordPayload.decode(sent.encode()).json,
      );
      await service.applyRemote('another-note', arrived);

      check(
        (await snapshotOf('another-note')).attachments,
      ).deepEquals([_photo, _drawing]);
    });

    test('a note with none emits no key at all', () async {
      final note = await service.createNote();

      final json = (await snapshotOf(note.id)).toJson();

      check(json.containsKey('attachments')).isFalse();
    });

    test('and a payload with no key reads as a note with none', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      final json = (await snapshotOf(note.id)).toJson()..remove('attachments');

      await service.applyRemote(note.id, NoteSnapshot.fromJson(json));

      check((await snapshotOf(note.id)).attachments).isEmpty();
    });

    test(
      'an arriving version replaces the set rather than adding to it',
      () async {
        // A snapshot is the whole note as of its version, so what it does not
        // name is not kept (`doc/adr/0011-one-snapshot-per-note.md`).
        final note = await service.createNote();
        await service.attach(note.id, _photo);
        final sibling = await snapshotOf(note.id);

        await service.applyRemote(
          note.id,
          NoteSnapshot(
            rank: sibling.rank,
            title: sibling.title,
            pinned: sibling.pinned,
            archived: sibling.archived,
            labelIds: sibling.labelIds,
            createdAt: sibling.createdAt,
            updatedAt: sibling.updatedAt,
            attachments: const [_drawing],
            document: sibling.document,
          ),
        );

        check((await snapshotOf(note.id)).attachments).deepEquals([_drawing]);
      },
    );

    test('forgetting a note takes its references with it, and deletes '
        'every blob it named', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      await service.attach(note.id, _drawing);

      await service.forget(note.id);

      final rows = await database.select(database.noteAttachments).get();
      check(rows).isEmpty();
      check(
        await queuedDeletes(),
      ).unorderedEquals([_photo.ciphertextHash, _drawing.ciphertextHash]);
    });

    test('forgetting a note deletes no picture another note still '
        'names', () async {
      // Never two notes for long -- an attachment belongs to one -- but the
      // rule reads what the tables say at the end of the write rather than
      // trusting that.
      final leaving = await service.createNote();
      final staying = await service.createNote();
      await service.attach(leaving.id, _photo);
      await service.attach(leaving.id, _drawing);
      await service.attach(staying.id, _drawing);

      await service.forget(leaving.id);

      check(await queuedDeletes()).deepEquals([_photo.ciphertextHash]);
    });

    test('an arriving version that drops a picture deletes nothing', () async {
      // Applying a version is not an act of this device: the device that
      // removed the picture owes its delete.
      final note = await service.createNote();
      await services.blobStore.storeAttached(
        ciphertextHash: _photo.ciphertextHash,
        bytes: const [1, 2, 3],
      );
      await service.attach(note.id, _photo);
      final json = (await snapshotOf(note.id)).toJson()..remove('attachments');

      await service.applyRemote(note.id, NoteSnapshot.fromJson(json));

      check(await queuedDeletes()).isEmpty();
      check(
        await services.blobStore.bytesOf(_photo.ciphertextHash),
      ).isNotNull();
    });

    test('trashing and restoring a note delete nothing', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);

      await service.trash(note.id);
      await service.restore(note.id);

      check(await queuedDeletes()).isEmpty();
    });
  });

  group('a conflict', () {
    NoteSnapshot forkedEdit({List<NoteAttachment> attachments = const []}) {
      final now = DateTime.now();
      return NoteSnapshot(
        rank: 'n',
        title: 'my version',
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: now,
        updatedAt: now,
        attachments: attachments,
        document: null,
      );
    }

    /// A note naming [_drawing], and the copy of an edit of it naming
    /// [_photo], as the outbox gate leaves them.
    Future<({String originalId, String copyId})> aConflict(
      NoteService notes,
    ) async {
      final original = await notes.createNote();
      await notes.attach(original.id, _drawing);
      await notes.keepBoth(
        original.id,
        forkedEdit(attachments: const [_photo]),
        basedOn: 'change-1',
      );
      final marks = await notes.watchCopyMarks().first;
      return (originalId: original.id, copyId: marks[original.id]!.copyId);
    }

    /// The review of [copyId], once it shows both sides.
    Future<ConflictReviewCubit> aReviewOf(
      String copyId,
      NoteService notes,
    ) async {
      final review = ConflictReviewCubit(noteService: notes, copyId: copyId);
      addTearDown(review.close);
      if (review.state.status != ConflictReviewStatus.comparing) {
        await review.stream.firstWhere(
          (state) => state.status == ConflictReviewStatus.comparing,
        );
      }
      return review;
    }

    test('keep both writes the copy naming the attachments it is '
        'handed', () async {
      // Which pictures those are was decided before the transaction, by the
      // record handler's prepare hook.
      final note = await service.createNote();

      await service.keepBoth(
        note.id,
        forkedEdit(attachments: const [_photo]),
        basedOn: 'change-1',
      );

      final copies = (await service.watchNotes(archived: false).first)
          .where((item) => item.note.copyCause != null)
          .toList();
      check(copies).single
          .has((i) => i.note.copyCause, 'cause')
          .equals(NoteCopyCause.editedInTwoPlaces);
      check(
        (await snapshotOf(copies.single.note.id)).attachments,
      ).deepEquals([_photo]);
    });

    test('keep mine moves the pictures onto the kept note, and the copy '
        'goes to the trash naming none', () async {
      final conflict = await aConflict(service);
      final review = await aReviewOf(conflict.copyId, service);

      await review.keepMine();
      await pumpEventQueue();

      // The user chose the copy's content, and its photographs are part of
      // what they chose.
      check(
        (await snapshotOf(conflict.originalId)).attachments,
      ).deepEquals([_photo]);
      final copy = await snapshotOf(conflict.copyId);
      check(copy.trashedAt).isNotNull();
      check(copy.attachments).isEmpty();
      check(await addressesNamedByTwoNotes(database)).isEmpty();
      // And the account hears it: the copy's version names nothing either.
      final queued = await database.select(database.recordSnapshots).get();
      final copyVersion = queued.lastWhere(
        (row) => row.recordId == conflict.copyId,
      );
      check(
        NoteSnapshot.fromJson(
          RecordPayload.decode(copyVersion.contentJson).json,
        ).attachments,
      ).isEmpty();
      // Nothing was sealed: the addresses moved.
      check(await services.blobStore.pendingUploads()).isEmpty();
    });

    test('keep mine deletes a picture only the original had, and none it '
        'moved from the copy', () async {
      final conflict = await aConflict(service);
      final review = await aReviewOf(conflict.copyId, service);

      await review.keepMine();
      await pumpEventQueue();

      // The original named the drawing and the copy the photo: the photo
      // moved, and the drawing went nowhere.
      check(await queuedDeletes()).deepEquals([_drawing.ciphertextHash]);
    });

    test('keep mine needs nobody signed in and none of the bytes', () async {
      final signedOutQueue = SnapshotQueue(database, debounce: Duration.zero);
      addTearDown(signedOutQueue.dispose);
      final signedOut = TestServices(
        database,
        signedOutQueue,
        blobService: () => null,
      ).notes;
      final conflict = await aConflict(signedOut);
      final review = await aReviewOf(conflict.copyId, signedOut);

      await review.keepMine();

      check(
        (await snapshotOf(conflict.originalId)).attachments,
      ).deepEquals([_photo]);
      check((await snapshotOf(conflict.copyId)).attachments).isEmpty();
    });

    test('a copy taken back out of the trash after keep mine has no '
        'pictures, because they are on the kept note', () async {
      final conflict = await aConflict(service);
      final review = await aReviewOf(conflict.copyId, service);
      await review.keepMine();

      await service.restore(conflict.copyId);

      check((await snapshotOf(conflict.copyId)).attachments).isEmpty();
      check(
        (await snapshotOf(conflict.originalId)).attachments,
      ).deepEquals([_photo]);
    });
  });

  group('what the notes list is handed', () {
    /// One picture, distinguishable by its address so an order reads back.
    NoteAttachment picture(int number) => NoteAttachment(
      ciphertextHash: '$number'.padLeft(64, 'c'),
      mime: 'image/png',
      width: 100 * number,
      height: 100,
    );

    Future<NoteListItem> onlyItem() async =>
        (await service.watchNotes(archived: false).first).single;

    test('a note carries the blobs it holds out of the list query', () async {
      final note = await service.createNote();
      await service.attach(note.id, picture(1));
      await service.attach(note.id, picture(2));

      check(
        (await onlyItem()).attachments,
      ).deepEquals([picture(1), picture(2)]);
    });

    test('in the record order, not the order the join happened to '
        'yield', () async {
      // The reversal is the collage's and lives in the packer. A query that
      // sorted for it would rearrange somebody's photographs.
      final note = await service.createNote();
      for (var number = 1; number <= 4; number++) {
        await service.attach(note.id, picture(number));
      }

      check(
        (await onlyItem()).attachments.map((each) => each.ciphertextHash),
      ).deepEquals([
        for (var number = 1; number <= 4; number++)
          picture(number).ciphertextHash,
      ]);
    });

    test('and a note with three labels draws each picture once, not three '
        'times', () async {
      // Two left joins cross-product: three labels and four pictures are
      // twelve rows for one note, and a grid built from them would draw the
      // same photograph three times over.
      final note = await service.createNote();
      for (var number = 1; number <= 4; number++) {
        await service.attach(note.id, picture(number));
      }
      for (final name in ['Groceries', 'Household', 'Weekends']) {
        await service.addLabel(
          noteId: note.id,
          labelId: await labels.idForName(name),
        );
      }

      final item = await onlyItem();
      check(item.attachments.length).equals(4);
      check(item.note.labelIds.length).equals(3);
    });

    test('a note holding none carries an empty list', () async {
      await service.createNote();

      check((await onlyItem()).attachments).isEmpty();
    });
  });

  group('a picture the account says is deleted', () {
    Future<NoteListItem> onlyItem() async =>
        (await service.watchNotes(archived: false).first).single;

    test('is left out of what a card and the editor draw', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      await service.attach(note.id, _drawing);

      services.blobStore.rememberDeletedOnAccount(_photo.ciphertextHash);

      check((await onlyItem()).attachments).deepEquals([_drawing]);
      check(
        await service.watchAttachments(note.id).first,
      ).deepEquals([_drawing]);
    });

    test('and a list already being drawn is drawn again without it', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      final drawn = <List<NoteAttachment>>[];
      final watching = service.watchAttachments(note.id).listen(drawn.add);
      addTearDown(watching.cancel);
      await pumpEventQueue();

      services.blobStore.rememberDeletedOnAccount(_photo.ciphertextHash);
      await pumpEventQueue();

      check(drawn).length.equals(2);
      check(drawn.first).deepEquals([_photo]);
      check(drawn.last).isEmpty();
    });

    test('stays on the note: saving it pushes the entry and deletes '
        'nothing', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      services.blobStore.rememberDeletedOnAccount(_photo.ciphertextHash);
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.updateTitle(note.id, 'typed after the answer');
      await pumpEventQueue();

      check((await latestQueued()).attachments).deepEquals([_photo]);
      check(await queuedDeletes()).isEmpty();
    });

    test('stays on the note when another picture is taken off it', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      await service.attach(note.id, _drawing);
      services.blobStore.rememberDeletedOnAccount(_photo.ciphertextHash);
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.detach(note.id, _drawing.ciphertextHash);
      await pumpEventQueue();

      check((await latestQueued()).attachments).deepEquals([_photo]);
      check(await queuedDeletes()).deepEquals([_drawing.ciphertextHash]);
    });
  });

  group('a note whose only content is an attachment', () {
    test('is not discarded when the editor that made it closes', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);

      await service.endSession(note.id, discardIfEmpty: true);

      check(
        await service.getNote(note.id),
      ).isNotNull().has((n) => n.trashedAt, 'trashedAt').isNull();
    });

    test('while one with neither words nor blobs still is', () async {
      final note = await service.createNote();

      await service.endSession(note.id, discardIfEmpty: true);

      check(
        await service.getNote(note.id),
      ).isNotNull().has((n) => n.trashedAt, 'trashedAt').isNotNull();
    });

    test('and one whose attachment was taken off again is discarded', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);
      await service.detach(note.id, _photo.ciphertextHash);

      await service.endSession(note.id, discardIfEmpty: true);

      check(
        await service.getNote(note.id),
      ).isNotNull().has((n) => n.trashedAt, 'trashedAt').isNotNull();
    });

    test('is announced to the account with its reference on it', () async {
      final note = await service.createNote();
      await service.attach(note.id, _photo);

      await service.endSession(note.id, discardIfEmpty: true);
      await pumpEventQueue();

      final queued = await latestQueued();
      check(queued.trashedAt).isNull();
      check(queued.attachments).deepEquals([_photo]);
    });

    test('and body text still counts on its own', () async {
      final note = await service.createNote();
      final document = Document.blank()
        ..insert([0], [paragraphNode(text: 'words')]);
      await service.recordTransaction(
        noteId: note.id,
        documentJson: document.toJson(),
      );

      await service.endSession(note.id, discardIfEmpty: true);

      check(
        await service.getNote(note.id),
      ).isNotNull().has((n) => n.trashedAt, 'trashedAt').isNull();
    });
  });
}
