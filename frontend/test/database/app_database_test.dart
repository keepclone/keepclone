import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/domain/record_kind.dart';

void main() {
  late AppDatabase database;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => database.close());

  test('inserting a note makes it readable back', () async {
    final now = DateTime.now();
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'note-1',
            titleFolded: '',
            createdAt: now,
            updatedAt: now,
          ),
        );

    final row = await (database.select(
      database.notes,
    )..where((t) => t.id.equals('note-1'))).getSingle();

    check(row.id).equals('note-1');
    check(row.pinned).isFalse();
    check(row.archived).isFalse();
  });

  test('watching notes emits on insert', () async {
    final now = DateTime.now();
    final emissions = <int>[];
    final subscription = database
        .select(database.notes)
        .watch()
        .listen((rows) => emissions.add(rows.length));
    addTearDown(subscription.cancel);

    await pumpEventQueue();
    check(emissions).deepEquals([0]);

    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'note-1',
            titleFolded: '',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await pumpEventQueue();

    check(emissions).deepEquals([0, 1]);
  });

  test('a queued snapshot waits in the outbox until it is pushed', () async {
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: 'change-1',
            recordId: 'note-1',
            kind: RecordKind.note,
            contentJson: '{}',
            createdAt: DateTime.now(),
          ),
        );

    final rows = await database.select(database.recordSnapshots).get();
    check(rows).single.has((r) => r.recordId, 'recordId').equals('note-1');
  });
}
