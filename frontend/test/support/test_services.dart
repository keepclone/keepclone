import 'package:keepclone/auth/data/device_name_repository.dart';
import 'package:keepclone/auth/domain/device_name_service.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_ids.dart';

import 'test_keys.dart';

/// The four feature services over one database and one queue, wired exactly
/// as `SettingsModule`, `NotesModule` and `AuthModule` wire them.
///
/// A test that drives a service builds one of these rather than assembling
/// the pieces itself, so that no test can pass against a wiring the app does
/// not actually use.
class TestServices {
  factory TestServices(
    AppDatabase database,
    SnapshotQueue snapshots, {
    RecordIds Function() recordIds = testRecordIds,
  }) {
    final transactor = DatabaseTransactor(database);
    final settings = SettingsService(
      repository: SettingsRepository(database),
      snapshots: snapshots,
      transactor: transactor,
      recordIds: recordIds,
    );
    return TestServices._(
      transactor: transactor,
      settings: settings,
      notes: NoteService(
        notes: NoteRepository(database),
        documents: DocumentRepository(database),
        snapshots: snapshots,
        transactor: transactor,
      ),
      labels: LabelService(
        repository: LabelRepository(database),
        snapshots: snapshots,
        transactor: transactor,
        settings: settings,
      ),
      devices: DeviceNameService(
        repository: DeviceNameRepository(database),
        snapshots: snapshots,
        transactor: transactor,
        settings: settings,
      ),
    );
  }

  TestServices._({
    required this.transactor,
    required this.settings,
    required this.notes,
    required this.labels,
    required this.devices,
  });

  final Transactor transactor;
  final SettingsService settings;
  final NoteService notes;
  final LabelService labels;
  final DeviceNameService devices;
}
