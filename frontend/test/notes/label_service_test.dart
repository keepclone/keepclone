import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/notes/domain/labels_snapshot.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import '../support/test_services.dart';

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
}
