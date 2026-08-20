import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/notes/domain/labels_snapshot.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import '../support/test_services.dart';

/// A note id that no `notes` row answers to. Shaped like every other record
/// id, because the outbox rejects one that is not.
const missingNote = '2c5f39cb-3fb2-4e4c-b406-dd3c8a0f2b12';

const trashedNote = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c04';

/// A note id the outbox refuses, because it is shaped unlike every other
/// record id (`B005`). Nothing normalises what reaches `note_labels`.
const malformedNote = 'note-1';

/// Two stamps a minute apart, for the tests where which entry is older
/// decides the outcome.
final earlier = DateTime.utc(2026, 8, 1, 9);
final later = earlier.add(const Duration(minutes: 1));

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late LabelService labels;
  late NoteService notes;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    final services = TestServices(database, queue);
    labels = services.labels;
    notes = services.notes;
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  Future<List<String>> activeNames() async =>
      (await labels.index()).active.map((label) => label.name).toList();

  Future<List<String>> labelIdsOf(String noteId) async =>
      (await notes.getNote(noteId))!.labelIds;

  test('a label can exist without any notes', () async {
    // The whole reason labels became entities: Keep lets you create one
    // before anything carries it.
    await labels.create('work');

    check(await activeNames()).deepEquals(['work']);
  });

  test('creating a duplicate reports the collision', () async {
    await labels.create('work');

    check(await labels.create('work')).isNull();
    check(await activeNames()).deepEquals(['work']);
  });

  test('a spelling that only differs by accent is the same label', () async {
    // Names match by the rule they sort by, so "Strasse" cannot arrive as a
    // second label filed next to the one already there.
    final id = (await labels.create('Straße'))!;

    check(await labels.create('Strasse')).isNull();
    check(await labels.idForName('STRASSE')).equals(id);
    check(await activeNames()).deepEquals(['Straße']);
  });

  test('renaming onto another spelling of a name is refused', () async {
    final work = (await labels.create('work'))!;
    await labels.create('Zürich');

    check(await labels.rename(id: work, name: 'zurich')).isFalse();
    check(await activeNames()).deepEquals(['work', 'Zürich']);
  });

  test('blank names are not labels', () async {
    check(await labels.create('   ')).isNull();
    check(await activeNames()).isEmpty();
  });

  test('renaming rewrites no note at all', () async {
    // The point of ids: a rename is one write here, not one per note.
    final note = await notes.createNote();
    final id = (await labels.create('work'))!;
    await notes.addLabel(noteId: note.id, labelId: id);

    check(await labels.rename(id: id, name: 'job')).isTrue();

    check(await labelIdsOf(note.id)).deepEquals([id]);
    check((await labels.index()).nameOf(id)).equals('job');
  });

  test('renaming onto an existing label is refused', () async {
    final work = (await labels.create('work'))!;
    await labels.create('urgent');

    check(await labels.rename(id: work, name: 'urgent')).isFalse();
    check(await activeNames()).deepEquals(['urgent', 'work']);
  });

  test('trashing hides a label without touching any note', () async {
    final note = await notes.createNote();
    final id = (await labels.create('work'))!;
    await notes.addLabel(noteId: note.id, labelId: id);

    await labels.trash(id);

    // The note still holds the id -- that is what makes this reversible --
    // but nothing resolves it to a name any more.
    check(await labelIdsOf(note.id)).deepEquals([id]);
    check((await labels.index()).nameOf(id)).isNull();
    check(await activeNames()).isEmpty();
  });

  test('restoring puts the label back on the notes that kept it', () async {
    final note = await notes.createNote();
    final id = (await labels.create('work'))!;
    await notes.addLabel(noteId: note.id, labelId: id);
    await labels.trash(id);

    await labels.restore(id);

    check(
      (await labels.index())
          .activeOf(await labelIdsOf(note.id))
          .map((label) => label.name),
    ).deepEquals(['work']);
  });

  test('purging strips the id from every note and leaves a marker', () async {
    final note = await notes.createNote();
    final work = (await labels.create('work'))!;
    final urgent = (await labels.create('urgent'))!;
    await notes.addLabel(noteId: note.id, labelId: work);
    await notes.addLabel(noteId: note.id, labelId: urgent);

    await labels.purge(work);

    check(await labelIdsOf(note.id)).deepEquals([urgent]);
    // The entry stays as a bare marker so a device that has not caught up
    // still resolves the id it is holding.
    check((await labels.index()).resolve(work)).isA<PurgedLabel>();
  });

  test('purging also strips ids that were merged into it', () async {
    final note = await notes.createNote();
    final winner = (await labels.create('work'))!;
    final loser = (await labels.create('werk'))!;
    await notes.addLabel(noteId: note.id, labelId: loser);
    await labels.merge(loserId: loser, winnerId: winner);

    await labels.purge(winner);

    check(await labelIdsOf(note.id)).isEmpty();
  });

  test('merging aliases the loser without rewriting notes', () async {
    final note = await notes.createNote();
    final winner = (await labels.create('work'))!;
    final loser = (await labels.create('werk'))!;
    await notes.addLabel(noteId: note.id, labelId: loser);

    await labels.merge(loserId: loser, winnerId: winner);

    check(await labelIdsOf(note.id)).deepEquals([loser]);
    check((await labels.index()).nameOf(loser)).equals('work');
  });

  test('a name in the trash is reused rather than duplicated', () async {
    final id = (await labels.create('work'))!;
    await labels.trash(id);

    check(await labels.idForName('work')).equals(id);
    check(await activeNames()).deepEquals(['work']);
  });

  test('applying a remote record keeps labels created on both sides', () async {
    final mine = (await labels.create('work'))!;

    await labels.applyRemote(
      LabelsSnapshot({
        'theirs': ActiveLabel(
          id: 'theirs',
          updatedAt: DateTime.now(),
          name: 'home',
        ),
      }),
    );

    check(
      (await labels.index()).active.map((label) => label.id).toSet(),
    ).deepEquals({mine, 'theirs'});
  });

  test('two devices naming a label the same collapse to one alias', () async {
    // Concurrent offline creation is the only way this happens, and an
    // alias is how it is resolved -- notes are not rewritten.
    final mine = (await labels.create('work'))!;

    await labels.applyRemote(
      LabelsSnapshot({
        'theirs': ActiveLabel(
          id: 'theirs',
          updatedAt: DateTime.now().add(const Duration(minutes: 1)),
          name: 'work',
        ),
      }),
    );

    final index = await labels.index();
    check(index.active.map((label) => label.name)).deepEquals(['work']);
    check(
      index.resolve('theirs'),
    ).isNotNull().has((e) => e.id, 'id').equals(mine);
  });

  test(
    'two spellings an older build allowed collapse on the next record',
    () async {
      // The account this rule changes under: both rows are already on disk,
      // written when equality was case-only. Any arriving record collapses
      // them, because the pass reads the whole set rather than the entries
      // the snapshot brought -- here it brings an unrelated label.
      await LabelRepository(database).writeAll([
        ActiveLabel(id: 'first', updatedAt: earlier, name: 'Straße'),
        ActiveLabel(id: 'second', updatedAt: later, name: 'Strasse'),
      ]);

      await labels.applyRemote(
        LabelsSnapshot({
          'theirs': ActiveLabel(id: 'theirs', updatedAt: later, name: 'home'),
        }),
      );

      final index = await labels.index();
      check(await activeNames()).deepEquals(['home', 'Straße']);
      // The older entry wins, and the loser is an alias rather than a
      // deletion, so a note carrying it still resolves.
      check(
        index.resolve('second'),
      ).isNotNull().has((e) => e.id, 'id').equals('first');
    },
  );

  test('the first label writes settings, then the label set', () async {
    // Settings is minted here rather than at account creation: a record
    // that exists from an account's first moment is its lowest surviving
    // sequence, and so the easiest one to point at (`doc/security.md`).
    await labels.create('work');
    await pumpEventQueue();

    final queued = await database.select(database.recordSnapshots).get();
    check(
      queued.map((row) => row.kind),
    ).deepEquals([RecordKind.settings, RecordKind.labels]);
  });

  test('a later label change queues only the label set', () async {
    await labels.create('work');
    await pumpEventQueue();
    // Simulates the first flush having been acked: delivered rows leave the
    // outbox, so what remains is what this change queued.
    await database.delete(database.recordSnapshots).go();

    await labels.create('home');
    await pumpEventQueue();

    final pending = await database.select(database.recordSnapshots).get();
    check(pending.map((row) => row.kind)).deepEquals([RecordKind.labels]);
  });

  test('purging queues every note it rewrote', () async {
    final note = await notes.createNote();
    final id = (await labels.create('work'))!;
    await notes.addLabel(noteId: note.id, labelId: id);
    await pumpEventQueue();
    await database.delete(database.recordSnapshots).go();

    await labels.purge(id);
    await pumpEventQueue();

    final pending = await database.select(database.recordSnapshots).get();
    check(pending.map((row) => row.recordId)).contains(note.id);
  });

  test('purging queues nothing for a note that is not there', () async {
    // `note_labels` carries no foreign key, deliberately, so a row can name a
    // note that no longer exists. Queueing it promises the account a record
    // the assembler has nothing to build.
    //
    // Checked on the promise rather than on the outbox: a flush finds nothing
    // to assemble for a missing note, writes no snapshot and tidies the
    // promise away, so an outbox that has flushed looks the same either way.
    // Hence the long debounce -- it holds the promise still to be read.
    final debounced = SnapshotQueue(
      database,
      debounce: const Duration(days: 1),
    );
    addTearDown(debounced.dispose);
    final service = TestServices(database, debounced).labels;

    final id = (await service.create('work'))!;
    await database
        .into(database.noteLabels)
        .insert(NoteLabelsCompanion.insert(noteId: missingNote, labelId: id));

    await service.purge(id);

    final promised = await database.select(database.scheduledSnapshots).get();
    check(
      promised.map((row) => row.recordId),
    ).not((it) => it.contains(missingNote));
  });

  test('purging a label leaves a trashed note as due as it was', () async {
    // Retention runs from `trashedAt`, never from `updatedAt` (`B004`). A
    // label purge is an ordinary note edit, so it stamps `updatedAt` and
    // leaves the trash stamp alone: a note already due stays due.
    final id = (await labels.create('work'))!;
    final longAgo = DateTime.now().subtract(const Duration(days: 8));
    await notes.applyRemote(
      trashedNote,
      NoteSnapshot(
        rank: 'n',
        title: 'old',
        pinned: false,
        archived: false,
        labelIds: [id],
        createdAt: longAgo,
        updatedAt: longAgo,
        trashedAt: longAgo,
        document: null,
      ),
    );

    await labels.purge(id);

    check(await notes.trashedPastWindow()).deepEquals([trashedNote]);
  });

  test('a purge that cannot finish leaves the label carried', () async {
    // A purge that half-commits is the worst outcome available: the label
    // reads as gone and every note still carries an id resolving only to a
    // marker, with nothing left to strip it later.
    //
    // The failure is a real one rather than a fake: `note_labels` has no
    // foreign key and nothing normalises what goes into it, so it can name a
    // note whose id is not shaped like a record id -- which the outbox
    // refuses (`B005`).
    final note = await notes.createNote();
    final id = (await labels.create('work'))!;
    await notes.addLabel(noteId: note.id, labelId: id);
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: malformedNote,
            titleFolded: '',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
    await database
        .into(database.noteLabels)
        .insert(NoteLabelsCompanion.insert(noteId: malformedNote, labelId: id));

    await check(labels.purge(id)).throws<ArgumentError>();

    check((await labels.index()).resolve(id)).isA<ActiveLabel>();
    check(await labelIdsOf(note.id)).deepEquals([id]);
  });
}
