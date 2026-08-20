import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';

const _noteId = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';

/// The transaction boundary a service owns
/// (`doc/adr/0022-features-are-modules.md`).
void main() {
  late AppDatabase database;
  late Transactor transactor;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    transactor = DatabaseTransactor(database);
  });

  tearDown(() => database.close());

  Future<void> insertNote() async {
    final now = DateTime.now();
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: _noteId,
            titleFolded: '',
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  Future<int> noteCount() async =>
      (await database.select(database.notes).get()).length;

  test('work that finishes is committed', () async {
    await transactor.run(insertNote);

    check(await noteCount()).equals(1);
  });

  test('work that throws leaves nothing behind', () async {
    await check(
      transactor.run(() async {
        await insertNote();
        throw StateError('half way');
      }),
    ).throws<StateError>();

    check(await noteCount()).equals(0);
  });

  test('the result of the work is the result of the transaction', () async {
    check(await transactor.run(() async => 'answer')).equals('answer');
  });

  test('a nested run joins the transaction already open', () async {
    await check(
      transactor.run(() async {
        await transactor.run(insertNote);
        throw StateError('the outer one failed');
      }),
    ).throws<StateError>();

    // The inner block finished, and still went with the outer one: nothing
    // may commit while the transaction it belongs to is still open, or a
    // service calling another service's method would leave half a change
    // behind.
    check(await noteCount()).equals(0);
  });

  test('the transaction is visible from inside the work', () async {
    // The marker `T015` reads before it lets a record be scheduled. It is on
    // the zone rather than an argument, so a call several frames below the
    // service that opened the transaction can still see it.
    check(Transactor.inTransaction).isFalse();

    await transactor.run(() async {
      check(Transactor.inTransaction).isTrue();
    });

    check(Transactor.inTransaction).isFalse();
  });
}
