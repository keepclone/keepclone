import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// Every id an account puts on the wire has to be shaped like every other
/// one, or the odd one out identifies itself to anyone holding a database
/// dump -- see the settings residual in `doc/security.md`.
///
/// The check lives here, over the four places an id is actually born, rather
/// than only at the queue: `SnapshotQueue` enforces the same rule, but it
/// only sees the ids a test happens to exercise, and this names the minting
/// sites so a fifth one is a visible omission.
void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late NoteService notes;
  late LabelService labels;
  late SettingsService settings;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    final services = TestServices(database, queue);
    settings = services.settings;
    notes = services.notes;
    labels = services.labels;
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
    check(isRecordIdShape(testRecordIds().settings)).isTrue();
  });

  // An id of the wrong shape has to be refused in the shipped app, not only
  // where asserts run: `doc/security.md` and ADR-0018 both say the property
  // is established client-side and holds whatever the server does.
  //
  // The suite runs with asserts enabled, so no test here can execute under
  // release semantics. What these two prove instead is that the check does
  // not depend on those semantics at all: a failed assert is an
  // `AssertionError`, and demanding an `ArgumentError` passes only while the
  // rule is an ordinary `if` that no build mode strips.
  test('the queue refuses a record id of the wrong shape', () async {
    await check(
      queue.markDirty('note-1', RecordKind.note),
    ).throws<ArgumentError>(
      (error) => error.has((it) => it.invalidValue, 'id').equals('note-1'),
    );
  });

  test('a refused record id leaves nothing scheduled', () async {
    await check(
      queue.markDirty('note-1', RecordKind.note),
    ).throws<ArgumentError>();

    final scheduled = await database.select(database.scheduledSnapshots).get();

    check(scheduled).isEmpty();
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
