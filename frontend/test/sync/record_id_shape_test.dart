import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import '../support/test_keys.dart';

/// Every id an account puts on the wire has to be shaped like every other
/// one, or the odd one out identifies itself to anyone holding a database
/// dump -- see the settings residual in `doc/security.md`.
///
/// The check lives here, over the four places an id is actually born, rather
/// than only at the queue: `SnapshotQueue` asserts the same rule, but an
/// assert fires on the ids a test happens to exercise, and this names the
/// minting sites so a fifth one is a visible omission.
void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late NoteRepository notes;
  late LabelRepository labels;
  late SettingsRepository settings;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    settings = SettingsRepository(
      database,
      queue,
      recordIds: testRecordIds,
    );
    notes = NoteRepository(database, queue);
    labels = LabelRepository(database, queue, settings);
  });

  tearDown(() {
    queue.dispose();
    return database.close();
  });

  test('a minted note id is shaped like a record id', () async {
    final note = await notes.createNote();

    check(isRecordIdShape(note.id)).isTrue();
  });

  test('a minted label id is shaped like a record id', () async {
    final id = await labels.idForName('work');

    check(isRecordIdShape(id)).isTrue();
  });

  test('a minted labels record id is shaped like a record id', () async {
    final id = await settings.labelsRecordId();

    check(isRecordIdShape(id)).isTrue();
  });

  test('the derived settings record id is shaped like a record id', () async {
    check(isRecordIdShape(settings.settingsRecordId)).isTrue();
  });

  test('the shape rule rejects what it exists to catch', () {
    // Bare hex is what the derived settings id used to be, and the reason
    // this rule is written down at all.
    check(isRecordIdShape('9f8e7d6c5b4a39281706f5e4d3c2b1a0')).isFalse();
    // Right length and grammar, wrong version nibble.
    check(isRecordIdShape('0e2b1c9a-5f3d-1a4b-8c7e-6d5f4a3b2c1d')).isFalse();
    // Uppercase: a second spelling of the same id would defeat uniformity
    // just as surely, so the wire spelling is lowercase only.
    check(isRecordIdShape('0E2B1C9A-5F3D-4A4B-8C7E-6D5F4A3B2C1D')).isFalse();
  });
}
