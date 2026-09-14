import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/core/util/rank_between.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_copy_cause.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_sort_direction.dart';
import 'package:keepclone/notes/domain/note_sort_order.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/deleted_record.dart';
import 'package:keepclone/sync/domain/record_kind.dart';

import '../support/test_blobs.dart';
import '../support/test_services.dart';

/// A gateway whose promise cannot be written, which is the failure the
/// transaction rule exists for: a row saved on this device and owed to
/// nobody (`doc/adr/0016-snapshot-cadence-and-retention.md`).
///
/// Over a queue of its own, so that the shared queue keeps answering to the
/// gateway the rest of these tests drive.
class _FailingGateway extends RecordGateway {
  _FailingGateway(AppDatabase database)
    : super(SnapshotQueue(database), transactor: DatabaseTransactor(database));

  @override
  Future<void> markDirty(RecordKind kind, {String? subject}) async =>
      throw StateError('the promise could not be written');
}

/// A transactor that runs nothing at all.
///
/// Anything that reaches the database with one of these in place got there
/// without a transaction, which is the thing no service may do.
class _RefusingTransactor implements Transactor {
  @override
  Future<T> run<T>(Future<T> Function() work) async =>
      throw StateError('nothing writes outside a transaction');
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late NoteService service;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    // Zero debounce so a queued snapshot is observable without waiting; the
    // coalescing window itself is covered in snapshot_queue_test.dart.
    queue = SnapshotQueue(database, debounce: Duration.zero);
    services = TestServices(database, queue);
    service = services.notes;
  });

  tearDown(() {
    queue.dispose();
    return database.close();
  });

  /// A note that was written at [at], which `createNote` cannot express:
  /// ordering by `updatedAt` needs notes whose stamps differ by more than the
  /// second the column is stored to.
  Future<void> seedNote(String id, DateTime at) {
    final row = NotesCompanion.insert(
      rank: 'n',
      id: id,
      titleFolded: '',
      createdAt: at,
      updatedAt: at,
    );
    return database.into(database.notes).insert(row);
  }

  /// A note already in the trash at [at], stamped the way a batch delete
  /// leaves a selection: one `updatedAt` across the whole of it.
  Future<void> seedTrashedNote(String id, DateTime at) {
    final row = NotesCompanion.insert(
      rank: 'n',
      id: id,
      titleFolded: '',
      createdAt: at,
      updatedAt: at,
      trashedAt: Value(at),
    );
    return database.into(database.notes).insert(row);
  }

  Future<NoteSnapshot> latestQueued() async {
    final rows = await database.select(database.recordSnapshots).get();
    return NoteSnapshot.fromJson(
      RecordPayload.decode(rows.last.contentJson).json,
    );
  }

  test('creating a note persists it and queues a snapshot', () async {
    final note = await service.createNote();
    await pumpEventQueue();

    final fetched = await service.getNote(note.id);
    check(fetched).isNotNull().has((n) => n.id, 'id').equals(note.id);

    final queued = await database.select(database.recordSnapshots).get();
    check(queued).single.has((s) => s.recordId, 'recordId').equals(note.id);
  });

  test('a queued snapshot carries the whole note, not a field delta', () async {
    final note = await service.createNote();
    await service.updateTitle(note.id, 'Groceries');
    await service.togglePinned(note.id);
    await pumpEventQueue();

    final latest = await latestQueued();
    check(latest.title).equals('Groceries');
    check(latest.pinned).equals(true);
  });

  test('trashing hides a note without deleting it', () async {
    final note = await service.createNote();
    await service.trash(note.id);
    await pumpEventQueue();

    check(await service.watchNotes(archived: false).first).isEmpty();
    check(
      (await service.watchTrash().first).map((i) => i.note.id),
    ).deepEquals([note.id]);

    // Deletion converges through this stamp, so it has to reach the wire.
    check((await latestQueued()).trashedAt).isNotNull();
  });

  test('a later write to a trashed note leaves its stamp alone', () async {
    // The stamp is what retention is measured from. A label unlinked from a
    // trashed note, or the rewrite a label deleted for good forces, moves
    // `updatedAt` -- and must not postpone the purge by seven more days.
    final note = await service.createNote();
    await service.trash(note.id);
    await pumpEventQueue();
    final trashedAt = (await latestQueued()).trashedAt;

    await service.touch(note.id);
    await pumpEventQueue();

    check((await latestQueued()).trashedAt).equals(trashedAt);
  });

  test('trashing a note already in the trash keeps its stamp', () async {
    // Re-stamping would postpone a purge that is already due, and there is
    // no version to push for an edit that did not happen.
    final note = await service.createNote();
    await service.trash(note.id);
    await pumpEventQueue();
    final firstStamp = (await latestQueued()).trashedAt;
    final queuedAfterTrashing = await database
        .select(database.recordSnapshots)
        .get();

    await service.trash(note.id);
    await pumpEventQueue();

    check((await latestQueued()).trashedAt).equals(firstStamp);
    check(
      await database.select(database.recordSnapshots).get(),
    ).length.equals(queuedAfterTrashing.length);
  });

  test('restoring brings a note back', () async {
    final note = await service.createNote();
    await service.trash(note.id);
    await service.restore(note.id);
    await pumpEventQueue();

    // A sibling reads the cleared stamp as a live note, so the restore has
    // to reach the wire as an absent field rather than as nothing at all.
    check((await latestQueued()).trashedAt).isNull();

    check(
      (await service.watchNotes(archived: false).first).map((i) => i.note.id),
    ).deepEquals([note.id]);
  });

  test('a note deleted forever is purgeable before its window is up', () async {
    // The second trigger a purge now has: the first is the window elapsing,
    // and this one does not wait for it
    // (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
    final note = await service.createNote();
    await service.trash(note.id);
    await pumpEventQueue();
    check(await service.trashedPastWindow()).isEmpty();

    await service.deleteForever(note.id);

    check(await service.trashedPastWindow()).deepEquals([note.id]);
  });

  test('a note deleted forever leaves the trash at once', () async {
    // What the screen shows has to follow the tap rather than the delete:
    // the row survives until the purge lands, and the user is finished with
    // it now.
    final note = await service.createNote();
    await service.trash(note.id);
    await pumpEventQueue();

    await service.deleteForever(note.id);

    check(await service.watchTrash().first).isEmpty();
    check(await service.watchNotes(archived: false).first).isEmpty();
  });

  test('deleting forever withdraws what the note still owes', () async {
    // A snapshot queued before the tap would push a version of a note being
    // destroyed, and on a sibling it would arrive after the tombstone.
    final note = await service.createNote();
    await service.updateTitle(note.id, 'Shopping list');
    await service.trash(note.id);
    await pumpEventQueue();
    check(await database.select(database.recordSnapshots).get()).isNotEmpty();

    await service.deleteForever(note.id);

    check(await database.select(database.recordSnapshots).get()).isEmpty();
    check(await database.select(database.scheduledSnapshots).get()).isEmpty();
  });

  test(
    'emptying the trash asks for every note in it, and only those',
    () async {
      final kept = await service.createNote();
      final first = await service.createNote();
      final second = await service.createNote();
      await service.trash(first.id);
      await service.trash(second.id);
      await pumpEventQueue();

      await service.emptyTrash();

      check(
        await service.trashedPastWindow(),
      ).unorderedEquals([first.id, second.id]);
      check(
        (await service.watchNotes(archived: false).first).map((i) => i.note.id),
      ).deepEquals([kept.id]);
    },
  );

  test('a purge asked for twice is still one delete', () async {
    // Emptying a trash that already holds a requested note is the ordinary
    // way to ask twice, and the account is owed one delete either way.
    final note = await service.createNote();
    await service.trash(note.id);
    await pumpEventQueue();

    await service.deleteForever(note.id);
    await service.emptyTrash();

    check(await service.trashedPastWindow()).deepEquals([note.id]);
  });

  test('a note expired and deleted forever is purgeable once', () async {
    // Both triggers naming the same note is one note and one delete, not a
    // record the purge pass would ask about twice.
    final expired = DateTime.now().subtract(const Duration(days: 10));
    await service.applyRemote(
      'expired-note',
      NoteSnapshot(
        rank: 'n',
        title: 'old',
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: expired,
        updatedAt: expired,
        trashedAt: expired,
        document: null,
      ),
    );

    await service.deleteForever('expired-note');

    check(await service.trashedPastWindow()).deepEquals(['expired-note']);
  });

  test('forgetting a note takes the purge it was asked for with it', () async {
    // The request has been answered. Left behind it would name a note this
    // device no longer has, and every later pass would ask again.
    final note = await service.createNote();
    await service.trash(note.id);
    await service.deleteForever(note.id);
    await pumpEventQueue();

    await service.forget(note.id);

    check(await service.trashedPastWindow()).isEmpty();
  });

  test('addLabel and removeLabel record label ids, unchanged', () async {
    // Stored exactly as given: canonicalising an id here would show label
    // edits nobody made in the note's retained history. A set, not a list --
    // nothing stores an order, because the UI sorts them by name.
    final note = await service.createNote();
    await service.addLabel(noteId: note.id, labelId: 'label-work');
    await service.addLabel(noteId: note.id, labelId: 'label-urgent');

    var fetched = await service.getNote(note.id);
    check(fetched!.labelIds.toSet()).deepEquals({'label-work', 'label-urgent'});

    await service.removeLabel(noteId: note.id, labelId: 'label-work');
    fetched = await service.getNote(note.id);
    check(fetched!.labelIds).deepEquals(['label-urgent']);
  });

  test('a note with no labels still appears in the list', () async {
    // The join has to be a left join: an inner one would silently drop
    // every unlabelled note, which is most of them.
    final labelled = await service.createNote();
    final bare = await service.createNote();
    await service.addLabel(noteId: labelled.id, labelId: 'label-work');

    final notes = await service.watchNotes(archived: false).first;

    check(
      notes.map((i) => i.note.id).toSet(),
    ).deepEquals({labelled.id, bare.id});
  });

  test('adding a label queues the note that changed', () async {
    // The label lives in another table, so nothing on the note's own row
    // moved -- but the snapshot it syncs as did.
    final note = await service.createNote();
    await pumpEventQueue();
    // Simulates the creation snapshot having been delivered: an acked row
    // leaves the outbox, so what remains is what the label change queued.
    await database.delete(database.recordSnapshots).go();

    await service.addLabel(noteId: note.id, labelId: 'label-work');
    await pumpEventQueue();

    check((await latestQueued()).labelIds).deepEquals(['label-work']);
  });

  test('watchNotes only emits notes matching the archived filter', () async {
    final active = await service.createNote();
    final archived = await service.createNote();
    await service.toggleArchived(archived.id);

    final activeNotes = await service.watchNotes(archived: false).first;
    final archivedNotes = await service.watchNotes(archived: true).first;

    check(activeNotes.map((i) => i.note.id)).deepEquals([active.id]);
    check(archivedNotes.map((i) => i.note.id)).deepEquals([archived.id]);
  });

  Map<String, Object?> documentSaying(String text) {
    final document = Document.blank()..insert([0], [paragraphNode(text: text)]);
    return document.toJson();
  }

  test("the notes list carries each note's preview", () async {
    final note = await service.createNote();
    await service.recordTransaction(
      noteId: note.id,
      documentJson: documentSaying('milk, bread and coffee'),
    );

    final items = await service.watchNotes(archived: false).first;

    // Everything a card renders comes out of the one query, so the card
    // never has to go and read the document itself.
    check(items).single
        .has((i) => i.preview.plainText, 'preview')
        .equals('milk, bread and coffee');
  });

  test('a note nobody has opened has an empty preview', () async {
    await service.createNote();

    final items = await service.watchNotes(archived: false).first;

    // No document row at all, which the left outer join reads as the empty
    // preview the card has always shown for one.
    check(items).single.has((i) => i.preview.plainText, 'preview').isEmpty();
  });

  test('a note from another device arrives with its preview', () async {
    // Asserted rather than left to the shared write path, because the
    // failure is silent: a synced note would simply look empty.
    await service.applyRemote(
      'note-from-sibling',
      remoteSnapshot(document: documentSaying('written elsewhere')),
    );

    final items = await service.watchNotes(archived: false).first;

    check(items).single
        .has((i) => i.preview.plainText, 'preview')
        .equals('written elsewhere');
  });

  test("the trash carries each note's preview", () async {
    final note = await service.createNote();
    await service.recordTransaction(
      noteId: note.id,
      documentJson: documentSaying('milk, bread and coffee'),
    );
    await service.trash(note.id);

    final items = await service.watchTrash().first;

    // The trash asks the same query for the same thing the list does, so its
    // card builds without going near the document either.
    check(items).single
        .has((i) => i.preview.plainText, 'preview')
        .equals('milk, bread and coffee');
  });

  test('a trashed note nobody opened has an empty preview', () async {
    final note = await service.createNote();
    await service.trash(note.id);

    final items = await service.watchTrash().first;

    // The left-outer half, and the trash is where it matters most: an inner
    // join would drop the card entirely rather than show it empty, and old
    // notes nobody ever opened are exactly what ends up here.
    check(items).single.has((i) => i.preview.plainText, 'preview').isEmpty();
  });

  test('pinned notes are ordered before unpinned notes', () async {
    final first = await service.createNote();
    final second = await service.createNote();
    await service.togglePinned(second.id);

    final notes = await service.watchNotes(archived: false).first;

    check(notes.first.note.id).equals(second.id);
    check(notes.last.note.id).equals(first.id);
  });

  test('a toggle moves a note to the front of the last-edited list', () async {
    // Toggled twice, so the note ends up as unpinned as it started and the
    // ordering can only have come from the stamp. Both notes are seeded with
    // times of their own: `updatedAt` is stored to the second, so two notes
    // written in the same one would tie and prove nothing.
    const older = '11111111-1111-4111-8111-111111111111';
    const newer = '22222222-2222-4222-8222-222222222222';
    await seedNote(older, DateTime.now().subtract(const Duration(days: 2)));
    await seedNote(newer, DateTime.now().subtract(const Duration(days: 1)));
    final before = await service.watchNotes(archived: false).first;
    check(before.map((i) => i.note.id)).deepEquals([newer, older]);

    await service.togglePinned(older);
    await service.togglePinned(older);

    final after = await service.watchNotes(archived: false).first;
    check(after.map((i) => i.note.id)).deepEquals([older, newer]);
  });

  group('the title order', () {
    /// A titled note, written the way the app writes one: created here,
    /// then named. `createNote` takes no title -- a new note is untitled
    /// until the editor gives it one.
    Future<String> titledNote(String title) async {
      final note = await service.createNote();
      await service.updateTitle(note.id, title);
      return note.id;
    }

    Future<List<NoteListItem>> byTitle() =>
        service.watchNotes(archived: false, order: NoteSortOrder.title).first;

    test('files a name by its fold, not by its bytes', () async {
      for (final title in ['Zoo', 'Ärzte', 'apple', 'Zebra', 'Apfel']) {
        await titledNote(title);
      }

      // The raw column would give Apfel, Zebra, Zoo, apple, Ärzte: SQLite
      // compares UTF-8 bytes, so every lowercase initial lands after every
      // uppercase one and every accented one after `z`.
      check(
        (await byTitle()).map((i) => i.note.title),
      ).deepEquals(['Apfel', 'apple', 'Ärzte', 'Zebra', 'Zoo']);
    });

    test(
      'an untitled note comes after every titled one, newest first',
      () async {
        // Most notes in Keep have no title, and the empty fold sorts before
        // every letter -- left in the alphabet they would bury the titled run.
        const older = '11111111-1111-4111-8111-111111111111';
        const newer = '22222222-2222-4222-8222-222222222222';
        await seedNote(older, DateTime.now().subtract(const Duration(days: 2)));
        await seedNote(newer, DateTime.now().subtract(const Duration(days: 1)));
        final zoo = await titledNote('Zoo');

        check(
          (await byTitle()).map((i) => i.note.id),
        ).deepEquals([zoo, newer, older]);
      },
    );

    test(
      'two untitled notes edited in the same second keep one order',
      () async {
        // `updatedAt` is stored to the second, so these tie on every term but
        // the id. Seeded in reverse, so the order they come back in cannot be
        // the order they went in, and read twice, because a tie SQLite is free
        // to break either way is one that swaps between emissions.
        final sameSecond = DateTime.now();
        const first = '11111111-1111-4111-8111-111111111111';
        const second = '22222222-2222-4222-8222-222222222222';
        await seedNote(second, sameSecond);
        await seedNote(first, sameSecond);

        check(
          (await byTitle()).map((i) => i.note.id),
        ).deepEquals([first, second]);
        check(
          (await byTitle()).map((i) => i.note.id),
        ).deepEquals([first, second]);
      },
    );

    test('a pinned note still comes first, whatever its name', () async {
      await titledNote('Apfel');
      final zoo = await titledNote('Zoo');
      await service.togglePinned(zoo);

      check(
        (await byTitle()).map((i) => i.note.title),
      ).deepEquals(['Zoo', 'Apfel']);
    });
  });

  group('the two date orders', () {
    /// Both columns are stored to the second, and every batch on the
    /// multi-select bar writes its whole selection inside one transaction --
    /// colouring five notes at once lands five identical stamps. A tied run
    /// is an ordinary gesture here rather than a coincidence, so the
    /// closing `id` is what keeps the cards from swapping under the user.
    const first = '11111111-1111-4111-8111-111111111111';
    const second = '22222222-2222-4222-8222-222222222222';

    Future<List<String>> idsIn(
      NoteSortOrder order, [
      NoteSortDirection? direction,
    ]) async {
      final items = await service
          .watchNotes(archived: false, order: order, direction: direction)
          .first;
      return [for (final item in items) item.note.id];
    }

    /// The pair, seeded in reverse so the order they come back in cannot be
    /// the order they went in.
    Future<void> seedTiedPair() async {
      final sameSecond = DateTime.now();
      await seedNote(second, sameSecond);
      await seedNote(first, sameSecond);
    }

    test('two notes edited in the same second keep one order', () async {
      await seedTiedPair();

      // Read twice, because a tie SQLite is free to break either way is one
      // that swaps between emissions rather than one that comes back wrong
      // the first time.
      check(await idsIn(NoteSortOrder.lastEdited)).deepEquals([first, second]);
      check(await idsIn(NoteSortOrder.lastEdited)).deepEquals([first, second]);

      // The tie-break is literal: turning the order around reverses
      // `updated_at`, which these two share, and reaches nothing else.
      check(
        await idsIn(NoteSortOrder.lastEdited, NoteSortDirection.ascending),
      ).deepEquals([first, second]);
    });

    test('two notes created in the same second keep one order', () async {
      await seedTiedPair();

      check(await idsIn(NoteSortOrder.dateCreated)).deepEquals([first, second]);
      check(await idsIn(NoteSortOrder.dateCreated)).deepEquals([first, second]);
      check(
        await idsIn(NoteSortOrder.dateCreated, NoteSortDirection.ascending),
      ).deepEquals([first, second]);
    });

    test('two notes trashed in the same second keep one order', () async {
      // Inserted trashed rather than put there through `trashAll`, which
      // stamps `DateTime.now()` per note and so could straddle a second
      // boundary -- the tie is the thing under test and has to be certain.
      final sameSecond = DateTime.now();
      await seedTrashedNote(second, sameSecond);
      await seedTrashedNote(first, sameSecond);

      Future<List<String>> trashIds() async => [
        for (final item in await service.watchTrash().first) item.note.id,
      ];

      check(await trashIds()).deepEquals([first, second]);
      check(await trashIds()).deepEquals([first, second]);
    });
  });

  group('the direction an order runs in', () {
    /// A note written at [created] and last edited at [edited], which the
    /// two date orders have to disagree about: a note created first and
    /// edited last is what proves each order flips its own column and not
    /// the other one.
    Future<void> seedEditedNote(String id, DateTime created, DateTime edited) {
      final row = NotesCompanion.insert(
        rank: 'n',
        id: id,
        titleFolded: '',
        createdAt: created,
        updatedAt: edited,
      );
      return database.into(database.notes).insert(row);
    }

    Future<List<String>> idsIn(
      NoteSortOrder order, [
      NoteSortDirection? direction,
    ]) async {
      final items = await service
          .watchNotes(archived: false, order: order, direction: direction)
          .first;
      return [for (final item in items) item.note.id];
    }

    const first = '11111111-1111-4111-8111-111111111111';
    const second = '22222222-2222-4222-8222-222222222222';

    /// Two notes whose creation order is the reverse of their edit order.
    Future<void> seedCrossedPair() async {
      final now = DateTime.now();
      await seedEditedNote(
        first,
        now.subtract(const Duration(days: 4)),
        now.subtract(const Duration(days: 1)),
      );
      await seedEditedNote(
        second,
        now.subtract(const Duration(days: 3)),
        now.subtract(const Duration(days: 2)),
      );
    }

    test('last edited reversed reads oldest edit first', () async {
      await seedCrossedPair();

      check(await idsIn(NoteSortOrder.lastEdited)).deepEquals([first, second]);
      check(
        await idsIn(NoteSortOrder.lastEdited, NoteSortDirection.ascending),
      ).deepEquals([second, first]);
    });

    test('date created reversed reads oldest creation first', () async {
      // The same two notes, so a direction that reached `updatedAt` from
      // here would hand back the last-edited order instead of this one.
      await seedCrossedPair();

      check(await idsIn(NoteSortOrder.dateCreated)).deepEquals([second, first]);
      check(
        await idsIn(NoteSortOrder.dateCreated, NoteSortDirection.ascending),
      ).deepEquals([first, second]);
    });

    test('an order left unqualified runs the way it always did', () async {
      // What the nullable parameter is for: `descending` as a flat default
      // would turn an unqualified title order into Z to A, and every caller
      // that names an order and no direction into a caller of something
      // else.
      await seedCrossedPair();

      for (final order in NoteSortOrder.values) {
        check(
          await idsIn(order),
          because: '${order.label} left unqualified',
        ).deepEquals(await idsIn(order, order.naturalDirection));
      }
    });

    group('under the title order', () {
      /// The same five notes both directions are read over: two names, a
      /// pinned name that sorts between them, and an untitled pair edited a
      /// day apart.
      Future<({String pinned, String apfel, String zoo})>
      seedNamedNotes() async {
        final now = DateTime.now();
        await seedNote(first, now.subtract(const Duration(days: 2)));
        await seedNote(second, now.subtract(const Duration(days: 1)));
        final apfel = await service.createNote();
        await service.updateTitle(apfel.id, 'Apfel');
        final zoo = await service.createNote();
        await service.updateTitle(zoo.id, 'Zoo');
        final pinned = await service.createNote();
        await service.updateTitle(pinned.id, 'Milch');
        await service.togglePinned(pinned.id);
        return (pinned: pinned.id, apfel: apfel.id, zoo: zoo.id);
      }

      test('A to Z is what the order does with no direction', () async {
        final notes = await seedNamedNotes();

        check(
          await idsIn(NoteSortOrder.title),
        ).deepEquals([notes.pinned, notes.apfel, notes.zoo, second, first]);
      });

      test('Z to A turns the titled run around and nothing else', () async {
        final notes = await seedNamedNotes();

        // Every assertion here is a position rather than a membership: the
        // way this goes wrong is a direction reaching a term that is not
        // the alphabet, and that reorders the list without dropping
        // anything out of it. The pinned note is still first though its
        // name now sorts last of the three, and the untitled pair is still
        // the tail, still newest edited first.
        check(
          await idsIn(NoteSortOrder.title, NoteSortDirection.descending),
        ).deepEquals([notes.pinned, notes.zoo, notes.apfel, second, first]);
      });
    });
  });

  group('the manual order', () {
    Future<List<String>> manualOrder() async {
      final items = await service
          .watchNotes(archived: false, order: NoteSortOrder.manual)
          .first;
      return [for (final item in items) item.note.id];
    }

    Future<String> rankOf(String noteId) async {
      final row = await (database.select(
        database.notes,
      )..where((t) => t.id.equals(noteId))).getSingle();
      return row.rank;
    }

    test('every note this device makes is minted at the top', () async {
      final first = await service.createNote();
      final second = await service.createNote();
      final third = await service.createNote();

      check(await manualOrder()).deepEquals([third.id, second.id, first.id]);
    });

    test('a minted rank is below every note there is, not every visible '
        'one', () async {
      // Over the whole account, archived and trashed included: a note comes
      // back out of either without being reordered, and a "top" that only
      // cleared the active list would land underneath it when it did.
      final archived = await service.createNote();
      await service.toggleArchived(archived.id);
      final fresh = await service.createNote();

      check(await rankOf(fresh.id)).isLessThan(await rankOf(archived.id));
    });

    test('a conflict copy is minted at the top as well', () async {
      // A copy is a note this device made without being asked, so it goes
      // where everything this device makes goes. There is no original to
      // sit beside in `resolveDeleted`, and one rule has to cover both.
      final note = await service.createNote();
      final now = DateTime.now();

      await service.keepBoth(
        note.id,
        NoteSnapshot(
          rank: 'n',
          title: 'Groceries',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: now,
          updatedAt: now,
          document: null,
        ),
        basedOn: 'change-1',
      );

      final order = await manualOrder();
      check(order).length.equals(2);
      check(order.last).equals(note.id);
      // The forked payload's own rank is overwritten rather than inherited:
      // two notes claiming one position is what the id tie-break is for, not
      // what minting should produce.
      check(await rankOf(order.first)).not((r) => r.equals('n'));
    });

    test('a drop writes one rank, for the note that moved', () async {
      final bottom = await service.createNote();
      final middle = await service.createNote();
      final top = await service.createNote();
      final above = await rankOf(middle.id);
      final below = await rankOf(bottom.id);

      await service.setRank(top.id, rankBetween(above, below));

      check(await manualOrder()).deepEquals([middle.id, top.id, bottom.id]);
      // The two it landed between are untouched. Renumbering a neighbour is
      // the rebalance, and the rebalance is not what a drop does
      // (`doc/adr/0015-ordering-via-rank-strings.md`).
      check(await rankOf(middle.id)).equals(above);
      check(await rankOf(bottom.id)).equals(below);
    });

    test('and queues that one note, and no other', () async {
      final bottom = await service.createNote();
      final top = await service.createNote();
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.setRank(top.id, rankBetween(await rankOf(bottom.id), null));
      await pumpEventQueue();

      final queued = await database.select(database.recordSnapshots).get();
      check(queued).single.has((s) => s.recordId, 'recordId').equals(top.id);
    });

    test('two notes sharing a rank are ordered by id', () async {
      // Not a contrivance: minting is deterministic, so two devices that
      // were offline when they made their first note hold this pair, and
      // without the tie-break SQLite is free to answer differently on each
      // of them.
      const lower = '11111111-1111-4111-8111-111111111111';
      const higher = '22222222-2222-4222-8222-222222222222';
      final now = DateTime.now();
      await seedNote(higher, now);
      await seedNote(lower, now.subtract(const Duration(days: 1)));

      check(await manualOrder()).deepEquals([lower, higher]);
    });
  });

  group('the stored fold', () {
    Future<String?> foldOf(String noteId) async {
      final row = await (database.select(
        database.notes,
      )..where((t) => t.id.equals(noteId))).getSingleOrNull();
      return row?.titleFolded;
    }

    test('a note created on this device carries it', () async {
      // Driven at the repository, because a note created through the
      // service has no title to fold: it is named afterwards. What is
      // guarded is the path -- the column has no default, so this insert
      // cannot compile without the fold.
      const id = '11111111-1111-4111-8111-111111111111';
      final now = DateTime.now();
      await NoteRepository(database).insert(
        Note(
          rank: 'n',
          id: id,
          title: 'Ärzte',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: now,
          updatedAt: now,
        ),
      );

      check(await foldOf(id)).equals('arzte');
    });

    test(
      'a retitle rewrites it, so nothing stays filed under the old name',
      () async {
        final note = await service.createNote();
        await service.updateTitle(note.id, 'Zoo');
        await service.updateTitle(note.id, 'Straße');

        check(await foldOf(note.id)).equals('strasse');
      },
    );

    test('an edit that is not a retitle leaves it alone', () async {
      // The one the compiler cannot catch: `update` builds an all-optional
      // companion, so a write naming no title must not clear the fold.
      final note = await service.createNote();
      await service.updateTitle(note.id, 'Zoo');
      await service.togglePinned(note.id);

      check(await foldOf(note.id)).equals('zoo');
    });

    test('a snapshot applied from sync carries it', () async {
      const id = '33333333-3333-4333-8333-333333333333';
      final now = DateTime.now();
      await service.applyRemote(
        id,
        NoteSnapshot(
          rank: 'n',
          title: 'Öl',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: now,
          updatedAt: now,
          document: null,
        ),
      );

      check(await foldOf(id)).equals('ol');
    });
  });

  group('a note\'s colour', () {
    const coral = '#FAAFA8';

    Future<int> queuedCount() async =>
        (await database.select(database.recordSnapshots).get()).length;

    test('is written and owed to the account like any other edit', () async {
      final note = await service.createNote();
      await pumpEventQueue();
      final before = await queuedCount();

      await service.setColour(note.id, coral);
      await pumpEventQueue();

      check(
        await service.getNote(note.id),
      ).isNotNull().has((n) => n.colour, 'colour').equals(coral);
      check(await queuedCount()).equals(before + 1);
      check((await latestQueued()).colour).equals(coral);
    });

    test('set again to what it already is writes nothing', () async {
      // The sheet applies live and stays open, so a user comparing five
      // colours comes back past the one they started on. Without this that
      // would queue a version and restamp `updatedAt`, moving the note up a
      // list it never changed in.
      final note = await service.createNote();
      await service.setColour(note.id, coral);
      await pumpEventQueue();
      final before = await queuedCount();
      final unchanged = await service.getNote(note.id);

      await service.setColour(note.id, coral);
      await pumpEventQueue();

      check(await queuedCount()).equals(before);
      // `Note` compares by value, so this says nothing about it moved --
      // `updatedAt` included, which is what the list is ordered by.
      check(await service.getNote(note.id)).equals(unchanged);
    });

    test('cleared to Default stores nothing and queues a version', () async {
      // Default is a real choice rather than the absence of one, so it is an
      // edit the other devices are owed.
      final note = await service.createNote();
      await service.setColour(note.id, coral);
      await pumpEventQueue();
      final before = await queuedCount();

      await service.setColour(note.id, null);
      await pumpEventQueue();

      check(
        await service.getNote(note.id),
      ).isNotNull().has((n) => n.colour, 'colour').isNull();
      check(await queuedCount()).equals(before + 1);
      check((await latestQueued()).colour).isNull();
    });

    test(
      'this build cannot read is stored and pushed back unchanged',
      () async {
        // An importer may write a colour from a palette this app has never
        // heard of. It renders uncoloured here and has to reach the next
        // device intact, or a mixed fleet quietly strips it.
        const foreign = 'oklch(0.7 0.1 200)';
        final note = await service.createNote();
        final now = DateTime.now();

        await service.applyRemote(
          note.id,
          NoteSnapshot(
            rank: 'n',
            title: 'Groceries',
            pinned: false,
            archived: false,
            labelIds: const [],
            createdAt: now,
            updatedAt: now,
            colour: foreign,
            document: null,
          ),
        );
        await service.updateTitle(note.id, 'Shopping');
        await pumpEventQueue();

        check((await latestQueued()).colour).equals(foreign);
      },
    );

    test('travels with a conflict copy', () async {
      // The copy is the user's own edit kept as a note of its own, so it
      // carries what they set on it.
      final note = await service.createNote();
      final now = DateTime.now();

      await service.keepBoth(
        note.id,
        NoteSnapshot(
          rank: 'n',
          title: 'Groceries',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: now,
          updatedAt: now,
          colour: coral,
          document: null,
        ),
        basedOn: 'change-1',
      );

      final notes = await service.watchNotes(archived: false).first;
      // The cause is the handle: the copy keeps the title the user wrote, so
      // nothing about the title tells it from the note it forked off.
      final copy = notes.where((item) => item.note.copyCause != null);
      check(copy).single.has((i) => i.note.colour, 'colour').equals(coral);
    });
  });

  test('watchNote emits the note again every time it changes', () async {
    final note = await service.createNote();
    final titles = <String?>[];
    final subscription = service
        .watchNote(note.id)
        .listen((latest) => titles.add(latest?.title));
    addTearDown(subscription.cancel);
    await pumpEventQueue();

    await service.updateTitle(note.id, 'Groceries');
    await pumpEventQueue();
    await service.addLabel(noteId: note.id, labelId: 'label-work');
    await pumpEventQueue();

    // The label is on another table, and still an emission: what the watcher
    // is shown is the whole note, labels included.
    check(titles).deepEquals(['', 'Groceries', 'Groceries']);
  });

  test('watchNote emits nothing new for a change to another note', () async {
    // Drift re-runs a watched query on any write to the tables it reads, so
    // without deduplication every editor would redraw on every keystroke in
    // every other note.
    final watched = await service.createNote();
    final other = await service.createNote();
    final seen = <Note?>[];
    final subscription = service.watchNote(watched.id).listen(seen.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();

    await service.updateTitle(other.id, 'somewhere else');
    await pumpEventQueue();

    check(seen).length.equals(1);
  });

  test('watchNote goes null once the note is purged', () async {
    final note = await service.createNote();
    final seen = <Note?>[];
    final subscription = service.watchNote(note.id).listen(seen.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();

    await service.forget(note.id);
    await pumpEventQueue();

    check(seen.last).isNull();
  });

  test('a remote note applies without queueing anything', () async {
    // The property the whole intake path rests on: a device that queued what
    // it received would push it straight back and never settle.
    await service.applyRemote('note-from-sibling', remoteSnapshot());
    await pumpEventQueue();

    final fetched = await service.getNote('note-from-sibling');
    check(fetched).isNotNull().has((n) => n.title, 'title').equals('Groceries');
    check(await database.select(database.recordSnapshots).get()).isEmpty();
    check(await database.select(database.scheduledSnapshots).get()).isEmpty();
  });

  test('a remote note overwrites the local one wholesale', () async {
    final note = await service.createNote();
    await service.updateTitle(note.id, 'local');
    await service.addLabel(noteId: note.id, labelId: 'label-dropped');
    await pumpEventQueue();

    await service.applyRemote(
      note.id,
      remoteSnapshot(labelIds: const ['label-kept']),
    );

    final fetched = await service.getNote(note.id);
    check(fetched!.title).equals('Groceries');
    // Labels are replaced, not merged: the ids a snapshot names are the
    // complete set as of that version.
    check(fetched.labelIds).deepEquals(['label-kept']);
  });

  test('a remote note carries its document with it', () async {
    await service.applyRemote(
      'note-from-sibling',
      remoteSnapshot(document: const {'document': 'content'}),
    );

    final row = await (database.select(
      database.documents,
    )..where((t) => t.noteId.equals('note-from-sibling'))).getSingle();
    final content = jsonDecode(row.contentJson) as Map<String, Object?>;
    check(content).deepEquals({'document': 'content'});
  });

  test('an edit whose schedule fails leaves the note unedited', () async {
    final note = await service.createNote();
    final failing = NoteService(
      notes: NoteRepository(database),
      documents: DocumentRepository(database),
      heldVersions: HeldNoteVersionRepository(database),
      gateway: _FailingGateway(database),
      transactor: DatabaseTransactor(database),
      blobStore: _blobStoreOver(database),
    );

    await check(failing.updateTitle(note.id, 'typed')).throws<StateError>();

    // The one outcome the shared transaction exists to make impossible: a
    // title the user can see on this device that no other device will ever
    // be told about.
    check(
      await service.getNote(note.id),
    ).isNotNull().has((n) => n.title, 'title').equals('');
  });

  group('a batch over a selection', () {
    /// Two notes to act on, and a third the selection leaves alone.
    Future<List<Note>> threeNotes() async => [
      await service.createNote(),
      await service.createNote(),
      await service.createNote(),
    ];

    /// The record ids queued since the last time the queue was emptied.
    Future<Set<String>> queuedIds() async {
      final rows = await database.select(database.recordSnapshots).get();
      return rows.map((row) => row.recordId).toSet();
    }

    test('pins every note in it, and only those', () async {
      final notes = await threeNotes();

      await service.setPinned([notes[0].id, notes[1].id], pinned: true);

      check((await service.getNote(notes[0].id))!.pinned).isTrue();
      check((await service.getNote(notes[1].id))!.pinned).isTrue();
      check((await service.getNote(notes[2].id))!.pinned).isFalse();
    });

    test('sets the value rather than toggling each note', () async {
      // The mixed selection: one note is already pinned, and pinning must
      // leave it pinned rather than inverting it.
      final notes = await threeNotes();
      await service.togglePinned(notes[0].id);

      await service.setPinned([notes[0].id, notes[1].id], pinned: true);

      check((await service.getNote(notes[0].id))!.pinned).isTrue();
      check((await service.getNote(notes[1].id))!.pinned).isTrue();
    });

    test('unpins the same way', () async {
      final notes = await threeNotes();
      await service.setPinned([notes[0].id, notes[1].id], pinned: true);

      await service.setPinned([notes[0].id, notes[1].id], pinned: false);

      check((await service.getNote(notes[0].id))!.pinned).isFalse();
      check((await service.getNote(notes[1].id))!.pinned).isFalse();
    });

    test('archives every note in it, and takes them back out', () async {
      final notes = await threeNotes();

      await service.setArchived([notes[0].id, notes[1].id], archived: true);
      check((await service.watchNotes(archived: true).first).length).equals(2);

      await service.setArchived([notes[0].id, notes[1].id], archived: false);
      check(await service.watchNotes(archived: true).first).isEmpty();
    });

    test('colours every note in it', () async {
      final notes = await threeNotes();

      await service.setColourOfAll([notes[0].id, notes[1].id], '#FAAFA8');

      check((await service.getNote(notes[0].id))!.colour).equals('#FAAFA8');
      check((await service.getNote(notes[1].id))!.colour).equals('#FAAFA8');
      check((await service.getNote(notes[2].id))!.colour).isNull();
    });

    test('trashes every note in it, and restores them', () async {
      final notes = await threeNotes();

      await service.trashAll([notes[0].id, notes[1].id]);
      check(
        (await service.watchTrash().first).map((item) => item.note.id).toSet(),
      ).deepEquals({notes[0].id, notes[1].id});

      await service.restoreAll([notes[0].id, notes[1].id]);
      check(await service.watchTrash().first).isEmpty();
    });

    test('queues one version per note, because a note is one record', () async {
      // Nothing about a batch can be coalesced on the wire
      // (`doc/adr/0011-one-snapshot-per-note.md`): what the transaction buys
      // is that all of them are owed, or none is.
      final notes = await threeNotes();
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.setPinned([notes[0].id, notes[1].id], pinned: true);
      await pumpEventQueue();

      check(await queuedIds()).deepEquals({notes[0].id, notes[1].id});
    });

    test('lands whole or not at all', () async {
      // The failure the one transaction exists for: the second note's
      // promise cannot be written, and the first note must not keep the
      // edit it already made.
      final notes = await threeNotes();
      final failing = NoteService(
        notes: NoteRepository(database),
        documents: DocumentRepository(database),
        heldVersions: HeldNoteVersionRepository(database),
        gateway: _FailingGateway(database),
        transactor: DatabaseTransactor(database),
        blobStore: _blobStoreOver(database),
      );

      await check(
        failing.setPinned([notes[0].id, notes[1].id], pinned: true),
      ).throws<StateError>();

      check((await service.getNote(notes[0].id))!.pinned).isFalse();
      check((await service.getNote(notes[1].id))!.pinned).isFalse();
    });

    test('puts a label on the notes missing it, and leaves the rest', () async {
      final notes = await threeNotes();
      await service.addLabel(noteId: notes[0].id, labelId: 'label-work');

      await service.addLabelToAll(
        noteIds: [notes[0].id, notes[1].id],
        labelId: 'label-work',
      );

      check(
        (await service.getNote(notes[0].id))!.labelIds,
      ).deepEquals(['label-work']);
      check(
        (await service.getNote(notes[1].id))!.labelIds,
      ).deepEquals(['label-work']);
      check((await service.getNote(notes[2].id))!.labelIds).isEmpty();
    });

    test('takes every id given off every note given', () async {
      // Both sides of a merge, which is what a note that picked up two ids
      // for one label carries: leaving either behind resolves the label
      // straight back onto the note.
      final notes = await threeNotes();
      for (final note in notes.take(2)) {
        await service.addLabel(noteId: note.id, labelId: 'label-work');
        await service.addLabel(noteId: note.id, labelId: 'label-merged');
      }

      await service.removeLabelsFromAll(
        noteIds: [notes[0].id, notes[1].id],
        labelIds: ['label-work', 'label-merged'],
      );

      check((await service.getNote(notes[0].id))!.labelIds).isEmpty();
      check((await service.getNote(notes[1].id))!.labelIds).isEmpty();
    });

    test(
      'queues one version for a note whatever the links that moved',
      () async {
        // Two links off one note is one edit to one record, and a second
        // `touch` would stamp `updatedAt` twice for a change the user made
        // once.
        final note = await service.createNote();
        await service.addLabel(noteId: note.id, labelId: 'label-work');
        await service.addLabel(noteId: note.id, labelId: 'label-merged');
        final before = (await service.getNote(note.id))!.updatedAt;

        await service.removeLabelsFromAll(
          noteIds: [note.id],
          labelIds: ['label-work', 'label-merged'],
        );
        await pumpEventQueue();

        check((await latestQueued()).labelIds).isEmpty();
        check(
          (await service.getNote(note.id))!.updatedAt,
        ).isGreaterOrEqual(before);
      },
    );

    test('a note carrying none of the ids is left unqueued', () async {
      // Nothing changed on it, so there is no version to push -- the same
      // rule every single-note write here follows.
      final notes = await threeNotes();
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.removeLabelsFromAll(
        noteIds: [notes[0].id, notes[1].id],
        labelIds: ['label-work'],
      );
      await pumpEventQueue();

      check(await queuedIds()).isEmpty();
    });
  });

  test('nothing is written when the transaction cannot be opened', () async {
    final unguarded = NoteService(
      notes: NoteRepository(database),
      documents: DocumentRepository(database),
      heldVersions: HeldNoteVersionRepository(database),
      gateway: services.gateway,
      transactor: _RefusingTransactor(),
      blobStore: _blobStoreOver(database),
    );

    await check(unguarded.createNote()).throws<StateError>();

    // Not one row: the whole write path is inside the transaction, so there
    // is no half of it that can run beside one.
    check(await database.select(database.notes).get()).isEmpty();
    check(await database.select(database.scheduledSnapshots).get()).isEmpty();
  });

  group('a new note nobody wrote in', () {
    /// The note ids in the trash.
    Future<List<String>> trashed() async {
      final items = await service.watchTrash().first;
      return items.map((item) => item.note.id).toList();
    }

    test(
      'is discarded to the trash when its editor closes, and said so',
      () async {
        // Keep's discard: the note was created, and backing out without
        // writing anything puts it in the trash rather than deleting it.
        final note = await service.createNote();
        final discarded = <String>[];
        final subscription = service.discardedNotes.listen(discarded.add);
        addTearDown(subscription.cancel);

        await service.endSession(note.id, discardIfEmpty: true);
        await pumpEventQueue();

        check(await trashed()).deepEquals([note.id]);
        check(await service.watchNotes(archived: false).first).isEmpty();
        check(discarded).deepEquals([note.id]);
      },
    );

    test('is still empty with a label, a pin and an archive on it', () async {
      // None of those is content, which is Keep's reading: a pinned,
      // labelled note with no words in it is an empty note.
      final note = await service.createNote();
      await service.addLabel(noteId: note.id, labelId: 'label-work');
      await service.togglePinned(note.id);
      await service.toggleArchived(note.id);

      await service.endSession(note.id, discardIfEmpty: true);

      check(await trashed()).deepEquals([note.id]);
    });

    test('goes out as one trashed version, not an empty live one', () async {
      // The discard runs before the commit on close, so what the account is
      // told is that the note is in the trash -- rather than that an empty
      // note exists, corrected a moment later.
      final note = await service.createNote();

      await service.endSession(note.id, discardIfEmpty: true);
      await pumpEventQueue();

      check((await latestQueued()).trashedAt).isNotNull();
    });
  });

  group('a copy, and the three ways out of it', () {
    /// The forked edit a copy is written from: a whole note, as the payload
    /// frozen in the outbox would have carried it.
    NoteSnapshot forkedEdit({
      String title = 'Groceries, my version',
      Map<String, Object?>? document,
    }) {
      final now = DateTime.now();
      return NoteSnapshot(
        rank: 'n',
        title: title,
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: now,
        updatedAt: now,
        document: document,
      );
    }

    /// A note the account already has, and the copy that forked off it.
    Future<({String originalId, String copyId})> aConflict({
      String originalTitle = 'Groceries',
      String copyTitle = 'Groceries, my version',
      Map<String, Object?>? copyDocument,
    }) async {
      final original = await service.createNote();
      await service.updateTitle(original.id, originalTitle);
      await service.keepBoth(
        original.id,
        forkedEdit(title: copyTitle, document: copyDocument),
        basedOn: 'change-1',
      );
      final marks = await service.watchCopyMarks().first;
      final mark = marks[original.id]!;
      return (originalId: original.id, copyId: mark.copyId);
    }

    Future<Note> noteOf(String id) async => (await service.getNote(id))!;

    test('the outbox gate says the note was edited in two places', () async {
      final note = await service.createNote();

      await service.keepBoth(note.id, forkedEdit(), basedOn: 'change-1');

      final copies = (await service.watchNotes(archived: false).first)
          .where((item) => item.note.copyCause != null)
          .toList();
      check(copies).single
          .has((i) => i.note.copyCause, 'cause')
          .equals(NoteCopyCause.editedInTwoPlaces);
      // The title the user wrote, unchanged: the marking is on the record.
      check(copies.single.note.title).equals('Groceries, my version');
    });

    test('a rejoining device says the note was deleted elsewhere', () async {
      final gone = await service.createNote();

      await services.transactor.run(
        () => service.resolveDeleted([
          DeletedRecord(
            recordId: gone.id,
            branch: forkedEdit(title: 'written while away').toJson(),
            basedOn: 'change-1',
          ),
        ]),
      );

      final copies = (await service.watchNotes(archived: false).first)
          .where((item) => item.note.copyCause != null)
          .toList();
      check(copies).single
          .has((i) => i.note.copyCause, 'cause')
          .equals(NoteCopyCause.deletedElsewhere);
    });

    test('the cause survives a round trip through the payload', () async {
      final note = await service.createNote();
      await service.keepBoth(note.id, forkedEdit(), basedOn: 'change-1');
      await pumpEventQueue();

      final queued = await database.select(database.recordSnapshots).get();
      final copyRow = queued.firstWhere((row) => row.recordId != note.id);
      final json = RecordPayload.decode(copyRow.contentJson).json;

      check(json['copy_cause']).equals('edited_in_two_places');
      check(
        NoteSnapshot.fromJson(json).copyCause,
      ).equals(NoteCopyCause.editedInTwoPlaces);
    });

    test('both notes wear the mark while the conflict is open', () async {
      final conflict = await aConflict();

      final marks = await service.watchCopyMarks().first;

      // One conflict, reachable from either side and the same pair from
      // both -- which is what makes the review identical whichever card the
      // user tapped.
      check(marks.keys).unorderedEquals([conflict.copyId, conflict.originalId]);
      check(marks[conflict.copyId]).equals(marks[conflict.originalId]);
      check(marks[conflict.copyId])
          .isNotNull()
          .has((m) => m.originalId, 'originalId')
          .equals(conflict.originalId);
    });

    test('keep both leaves two ordinary notes and no marks', () async {
      final conflict = await aConflict();

      await service.keepBothOf(conflict.copyId);

      check(await service.watchCopyMarks().first).isEmpty();
      check(
        await noteOf(conflict.copyId),
      ).has((n) => n.trashedAt, 'trashedAt').isNull();
      check(
        await noteOf(conflict.originalId),
      ).has((n) => n.trashedAt, 'trashedAt').isNull();
      // The provenance stays: resolving a conflict clears the cause and
      // never the origin (`doc/adr/0027-fork-detection-and-resolution.md`).
      check(await noteOf(conflict.copyId))
          .has((n) => n.forkedFrom?.recordId, 'forkedFrom')
          .equals(conflict.originalId);
    });

    test('keep theirs trashes the copy and leaves the note', () async {
      final conflict = await aConflict();

      await service.keepTheirsOf(conflict.copyId);

      check(
        await noteOf(conflict.copyId),
      ).has((n) => n.trashedAt, 'trashedAt').isNotNull();
      check(
        await noteOf(conflict.originalId),
      ).has((n) => n.title, 'title').equals('Groceries');
      check(await service.watchCopyMarks().first).isEmpty();
    });

    test('keep mine writes the copy onto the note it forked off', () async {
      final document =
          (Document.blank()..insert([0], [paragraphNode(text: 'my body')]))
              .toJson();
      final conflict = await aConflict(copyDocument: document);
      final before = await noteOf(conflict.originalId);

      await service.keepMineOf(
        conflict.copyId,
        originalId: conflict.originalId,
      );

      // The original is the note that survives, wearing the copy's content:
      // it owns the shared history, so nothing of the past is left behind.
      final survivor = await noteOf(conflict.originalId);
      check(survivor.title).equals('Groceries, my version');
      check(survivor.trashedAt).isNull();
      check(
        await service.loadDocumentJson(conflict.originalId),
      ).isNotNull().contains('my body');
      // Its own place in the order and its own creation time, because those
      // identify the note rather than say what it holds.
      check(survivor.rank).equals(before.rank);
      check(survivor.createdAt).equals(before.createdAt);
      check(
        await noteOf(conflict.copyId),
      ).has((n) => n.trashedAt, 'trashedAt').isNotNull();
    });

    test('keep mine queues a version of each note, and no more', () async {
      final conflict = await aConflict();
      await pumpEventQueue();
      await database.delete(database.recordSnapshots).go();

      await service.keepMineOf(
        conflict.copyId,
        originalId: conflict.originalId,
      );
      await pumpEventQueue();

      final queued = await database.select(database.recordSnapshots).get();
      check(
        queued.map((row) => row.recordId),
      ).unorderedEquals([conflict.originalId, conflict.copyId]);
    });

    test('undoing a keep-one brings the marking back with the note', () async {
      final conflict = await aConflict();
      await service.keepTheirsOf(conflict.copyId);
      check(await service.watchCopyMarks().first).isEmpty();

      await service.restore(conflict.copyId);

      // The undo undoes the decision, not only the trashing: the mark is
      // derived from the copy being live rather than stored beside it.
      check(
        await service.watchCopyMarks().first,
      ).keys.unorderedEquals([conflict.copyId, conflict.originalId]);
    });

    test('a copy whose note is gone has nothing to compare', () async {
      final conflict = await aConflict();

      await service.forget(conflict.originalId);

      final marks = await service.watchCopyMarks().first;
      check(marks.keys).unorderedEquals([conflict.copyId]);
      check(
        marks[conflict.copyId],
      ).isNotNull().has((m) => m.isDangling, 'isDangling').isTrue();
    });

    test('a copy of a deleted note never had a counterpart', () async {
      final gone = await service.createNote();
      await services.transactor.run(
        () => service.resolveDeleted([
          DeletedRecord(
            recordId: gone.id,
            branch: forkedEdit(title: 'written while away').toJson(),
            basedOn: 'change-1',
          ),
        ]),
      );

      final marks = await service.watchCopyMarks().first;

      // The record it forked off was purged, so the mark is the copy's own
      // and the review degrades to the copy alone.
      check(
        marks.values,
      ).single.has((m) => m.isDangling, 'isDangling').isTrue();
      check(marks.keys).length.equals(1);
    });

    test('a trashed note is not a counterpart to compare against', () async {
      // Trashing the original by hand leaves the copy the only side there
      // is, so offering "keep mine" would resurrect a note on its way out.
      final conflict = await aConflict();

      await service.trash(conflict.originalId);

      final marks = await service.watchCopyMarks().first;
      check(marks.keys).unorderedEquals([conflict.copyId]);
      check(
        marks[conflict.copyId],
      ).isNotNull().has((m) => m.isDangling, 'isDangling').isTrue();
    });
  });

  group('the past a delete would take with it', () {
    /// A stale-based edit, as the outbox gate hands one over.
    NoteSnapshot forkedEdit(String title) {
      final now = DateTime.now();
      return NoteSnapshot(
        rank: 'n',
        title: title,
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: now,
        updatedAt: now,
        document: null,
      );
    }

    /// The copy [keepBoth] just minted off [noteId].
    Future<String> copyOf(String noteId, String title) async {
      final before = await database.select(database.notes).get();
      await service.keepBoth(noteId, forkedEdit(title), basedOn: 'change-1');
      final after = await database.select(database.notes).get();
      final known = {for (final row in before) row.id};
      return after.firstWhere((row) => !known.contains(row.id)).id;
    }

    test('a note nothing forked off costs nothing', () async {
      final note = await service.createNote();

      check(await service.countHistoryDependentsOf([note.id])).equals(0);
    });

    test('the note a copy forked off holds that copy\'s past', () async {
      final original = await service.createNote();
      final copyId = await copyOf(original.id, 'Groceries, my version');

      check(await service.countHistoryDependentsOf([original.id])).equals(1);
      // The copy's own history starts at the fork, so nothing hangs off it.
      check(await service.countHistoryDependentsOf([copyId])).equals(0);
    });

    test('a copy the user has already reviewed still counts', () async {
      // "Keep both" clears the cause and deliberately leaves `forked_from`
      // alone, so the dependency outlives the review that settled it
      // (`doc/adr/0027-fork-detection-and-resolution.md` §4).
      final original = await service.createNote();
      final copyId = await copyOf(original.id, 'Groceries, my version');

      await service.keepBothOf(copyId);

      check(await service.watchCopyMarks().first).isEmpty();
      check(await service.countHistoryDependentsOf([original.id])).equals(1);
    });

    test('a copy going in the same act does not count', () async {
      final original = await service.createNote();
      final copyId = await copyOf(original.id, 'Groceries, my version');

      check(
        await service.countHistoryDependentsOf([original.id, copyId]),
      ).equals(0);
    });

    test('a copy already in the trash is nothing left to lose', () async {
      final original = await service.createNote();
      final copyId = await copyOf(original.id, 'Groceries, my version');

      await service.trash(copyId);

      check(await service.countHistoryDependentsOf([original.id])).equals(0);
    });

    test(
      'a chain through the trash still reaches the note at the top',
      () async {
        // B -> A -> O with A trashed. A is not a dependent, and it is still
        // the link that makes B one.
        final original = await service.createNote();
        final middle = await copyOf(original.id, 'Groceries, my version');
        final leaf = await copyOf(middle, 'Groceries, my other version');
        await service.trash(middle);

        check(await service.countHistoryDependentsOf([original.id])).equals(1);
        check(await service.countHistoryDependentsOf([middle])).equals(1);
        check(await service.countHistoryDependentsOf([leaf])).equals(0);
      },
    );

    test(
      'a copy of a record this device no longer has costs nothing',
      () async {
        // The `deleted_elsewhere` case: the record it names was purged, so no
        // note here holds its past.
        final gone = await service.createNote();
        final finished = await services.transactor.run(
          () => service.resolveDeleted([
            DeletedRecord(
              recordId: gone.id,
              branch: forkedEdit('written while away').toJson(),
              basedOn: 'change-1',
            ),
          ]),
        );
        // What sync does next: the record the account deleted leaves the
        // device, and only the edit it never delivered stays behind.
        for (final noteId in finished) {
          await service.forget(noteId);
        }
        final notes = await service.watchNotes(archived: false).first;

        check(notes).single;
        check(
          await service.countHistoryDependentsOf([notes.single.note.id]),
        ).equals(0);
      },
    );

    test('nothing named is nothing to warn about', () async {
      check(await service.countHistoryDependentsOf(const [])).equals(0);
    });

    test('the window still expires a note other notes depend on', () async {
      // The one purge nobody is present to be asked about, and holding the
      // note back would be storage the user can neither see nor reclaim
      // (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`). What
      // answers this path is the line on the card, not a refusal here.
      final expired = DateTime.now().subtract(const Duration(days: 10));
      final original = await service.createNote();
      await copyOf(original.id, 'Groceries, my version');
      await service.applyRemote(
        original.id,
        NoteSnapshot(
          rank: 'n',
          title: 'Groceries',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: expired,
          updatedAt: expired,
          trashedAt: expired,
          document: null,
        ),
      );

      check(await service.countHistoryDependentsOf([original.id])).equals(1);
      check(await service.trashedPastWindow()).deepEquals([original.id]);
    });

    test('the trash reads the same dependency per note', () async {
      final original = await service.createNote();
      final copyId = await copyOf(original.id, 'Groceries, my version');
      await service.trash(original.id);

      final counts = await service.watchHistoryDependentCounts().first;

      check(counts).deepEquals({original.id: 1});
      check(counts[copyId]).isNull();
    });
  });

  group('a note that is kept', () {
    test('holds a title and survives its editor closing', () async {
      final note = await service.createNote();
      await service.updateTitle(note.id, 'Groceries');

      await service.endSession(note.id, discardIfEmpty: true);

      check(await service.watchTrash().first).isEmpty();
    });

    test('holds body text and survives its editor closing', () async {
      final note = await service.createNote();
      final document = Document.blank()
        ..insert([0], [paragraphNode(text: 'milk')]);
      await service.recordTransaction(
        noteId: note.id,
        documentJson: document.toJson(),
      );

      await service.endSession(note.id, discardIfEmpty: true);

      check(await service.watchTrash().first).isEmpty();
    });

    test('was emptied rather than never written in', () async {
      // An existing note the user emptied is an edit, not a discard: the
      // session did not create it, so nothing asks for one.
      final note = await service.createNote();
      await service.updateTitle(note.id, 'Groceries');
      await service.updateTitle(note.id, '');

      await service.endSession(note.id);

      check(await service.watchTrash().first).isEmpty();
    });
  });

  group('what names a picture, as sync asks it', () {
    String address(int seed) => '$seed'.padLeft(64, 'a');

    /// Puts [addresses] on note [id] in that order, without touching the
    /// note's own stamp the way [NoteService.attach] would.
    Future<void> seedAttachments(String id, List<String> addresses) async {
      for (final (position, each) in addresses.indexed) {
        await database
            .into(database.noteAttachments)
            .insert(
              NoteAttachmentsCompanion.insert(
                noteId: id,
                position: position,
                ciphertextHash: each,
                mime: 'image/png',
                width: const Value(4),
                height: const Value(3),
              ),
            );
      }
    }

    Future<void> holdVersionNaming(String id, Object? attachments) =>
        HeldNoteVersionRepository(database).hold(
          id,
          contentJson: jsonEncode({'attachments': attachments}),
          supersedes: null,
        );

    Map<String, Object?> entry(String address) => {
      'hash': address,
      'mime': 'image/png',
      'width': 4,
      'height': 3,
    };

    test('a held version names what it carries, beside the notes and the '
        'trash', () async {
      await seedNote('note-live', DateTime.utc(2026, 9, 1));
      await seedTrashedNote('note-trashed', DateTime.utc(2026, 9, 2));
      await seedAttachments('note-live', [address(1)]);
      await seedAttachments('note-trashed', [address(2)]);
      await holdVersionNaming('note-live', [entry(address(3))]);

      final named = await service.namedAmong({
        address(1),
        address(2),
        address(3),
        address(4),
      });

      check(named).deepEquals({address(1), address(2), address(3)});
    });

    test('a held version whose attachments make no sense names nothing, and '
        'throws nothing', () async {
      await seedNote('note-a', DateTime.utc(2026, 9, 1));
      await seedNote('note-b', DateTime.utc(2026, 9, 1));
      await seedAttachments('note-a', [address(1)]);
      await holdVersionNaming('note-a', 'not a list');
      await holdVersionNaming('note-b', [
        {'hash': 7},
        {'hash': '../keepclone.sqlite'},
        'not an entry',
        entry(address(2)),
      ]);

      check(
        await service.namedAmong({address(1), address(2), address(3)}),
      ).deepEquals({address(1), address(2)});
      check(
        await service.addressesNamed(),
      ).unorderedEquals([address(1), address(2)]);
    });

    test('every address comes newest note first, each note in its own order, '
        'and a held version right after its note', () async {
      await seedNote('note-old', DateTime.utc(2026, 9, 1));
      await seedNote('note-new', DateTime.utc(2026, 9, 3));
      await seedTrashedNote('note-middle', DateTime.utc(2026, 9, 2));
      await seedAttachments('note-old', [address(1), address(2)]);
      await seedAttachments('note-new', [address(4), address(3)]);
      await seedAttachments('note-middle', [address(5)]);
      await holdVersionNaming('note-old', [
        entry(address(2)),
        entry(address(6)),
      ]);

      check(await service.addressesNamed()).deepEquals([
        address(4),
        address(3),
        address(5),
        address(1),
        address(2),
        address(6),
      ]);
    });

    test('a held version for a note that names no picture of its own comes '
        'first', () async {
      await seedNote('note-typed-into', DateTime.utc(2026, 9, 1));
      await seedNote('note-newer', DateTime.utc(2026, 9, 3));
      await seedAttachments('note-newer', [address(1)]);
      await holdVersionNaming('note-typed-into', [entry(address(2))]);

      check(
        await service.addressesNamed(),
      ).deepEquals([address(2), address(1)]);
    });
  });
}

NoteSnapshot remoteSnapshot({
  List<String> labelIds = const [],
  Map<String, Object?>? document,
}) {
  final now = DateTime.now();
  return NoteSnapshot(
    rank: 'n',
    title: 'Groceries',
    pinned: false,
    archived: false,
    labelIds: labelIds,
    createdAt: now,
    updatedAt: now,
    document: document,
  );
}

/// A blob store over [database] whose bytes never reach a filesystem.
BlobStore _blobStoreOver(AppDatabase database) =>
    BlobStore(repository: BlobRepository(database), bytes: InMemoryBlobBytes());
