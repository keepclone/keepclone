import 'package:keepclone/auth/data/device_name_repository.dart';
import 'package:keepclone/auth/domain/device_name_service.dart';
import 'package:keepclone/auth/domain/devices_record_handler.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/labels_record_handler.dart';
import 'package:keepclone/notes/domain/note_record_handler.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/settings/domain/settings_record_handler.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/account_bootstrap.dart';
import 'package:keepclone/sync/domain/before_first_pull.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_ids.dart';

import 'test_keys.dart';

/// The four feature services over one database and one queue, wired exactly
/// as `SettingsModule`, `NotesModule` and `AuthModule` wire them.
///
/// A test that drives a service builds one of these rather than assembling
/// the pieces itself, so that no test can pass against a wiring the app does
/// not actually use.
///
/// **The record handlers are part of that wiring.** A service that is never
/// bound cannot apply or assemble anything, so a test built without them
/// would pass against a registration the app performs and the test does not
/// (`doc/adr/0023-records-route-to-their-domain.md`). The bindings are not
/// undone: nothing here has a lifetime, and the gateway goes with the test.
class TestServices {
  /// [trashRetention] is how long a trashed note is kept before the account
  /// may drop it. Left at the shipped seven days unless a test is about the
  /// purge itself, where waiting a week is not an option.
  factory TestServices(
    AppDatabase database,
    SnapshotQueue snapshots, {
    RecordIds Function() recordIds = testRecordIds,
    Duration trashRetention = const Duration(days: 7),
  }) {
    final transactor = DatabaseTransactor(database);
    final gateway = RecordGateway(snapshots, transactor: transactor);

    final settings = SettingsService(
      repository: SettingsRepository(database),
      gateway: gateway,
      transactor: transactor,
    );
    final notes = NoteService(
      notes: NoteRepository(database),
      documents: DocumentRepository(database),
      heldVersions: HeldNoteVersionRepository(database),
      gateway: gateway,
      transactor: transactor,
      trashRetention: trashRetention,
    );
    final labels = LabelService(
      repository: LabelRepository(database),
      notes: notes,
      gateway: gateway,
      transactor: transactor,
    );
    final devices = DeviceNameService(
      repository: DeviceNameRepository(database),
      gateway: gateway,
      transactor: transactor,
    );

    final settingsHandler = SettingsRecordHandler(recordIds: recordIds);
    final noteHandler = NoteRecordHandler(notes: notes);
    final labelsHandler = LabelsRecordHandler(settings: settings);
    final devicesHandler = DevicesRecordHandler(settings: settings);
    gateway.register(settingsHandler);
    gateway.register(noteHandler);
    gateway.register(labelsHandler);
    gateway.register(devicesHandler);
    settingsHandler.bind(
      apply: (recordId, payload) => settings.applyRemote(payload),
      assemble: (_) => settings.snapshot(),
    );
    noteHandler.bind(apply: notes.applyRemote, assemble: notes.snapshot);
    labelsHandler.bind(
      apply: (recordId, payload) => labels.applyRemote(payload),
      assemble: (_) async => labels.snapshot(),
    );
    devicesHandler.bind(
      apply: (recordId, payload) => devices.applyRemote(payload),
      assemble: (_) async => devices.snapshot(),
    );
    gateway.requireComposed();

    return TestServices._(
      transactor: transactor,
      gateway: gateway,
      beforeFirstPull: AccountBootstrap(gateway),
      settings: settings,
      notes: notes,
      labels: labels,
      devices: devices,
    );
  }

  TestServices._({
    required this.transactor,
    required this.gateway,
    required this.beforeFirstPull,
    required this.settings,
    required this.notes,
    required this.labels,
    required this.devices,
  });

  final Transactor transactor;
  final RecordGateway gateway;
  final BeforeFirstPull beforeFirstPull;
  final SettingsService settings;
  final NoteService notes;
  final LabelService labels;
  final DeviceNameService devices;
}
