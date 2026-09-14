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
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/account_bootstrap.dart';
import 'package:keepclone/sync/domain/before_first_pull.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:logging/logging.dart';

import 'test_blobs.dart';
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
/// undone, and the settings service's subscription to its own row is not
/// cancelled: both end with the database the test closes.
class TestServices {
  /// [trashWindow] pins how long a trashed note is kept, for a test about the
  /// purge itself, where waiting a week is not an option. Left unset, the
  /// note service reads the account's setting exactly as `NotesModule` wires
  /// it, so a test can change the window by changing the setting.
  ///
  /// [transactor] and [heldVersions] replace the transactor every service
  /// shares and the note service's held-version table, for a test that has
  /// to make something happen between a decision and the write acting on it.
  /// Left unset, they are the ones `app.dart` and `NotesModule` build.
  ///
  /// [blobService] is what the note service asks for when a copy needs a
  /// picture sealed again, which `app.dart` answers from the sync module.
  /// Left unset, it answers [TestServices.blobService]: a signed-in device's
  /// pipeline over [blobStore], whose server fails any call made to it.
  ///
  /// [noteLogger] is where the note service logs, for a test about what it
  /// says. Left unset, it is the service's own named logger.
  factory TestServices(
    AppDatabase database,
    SnapshotQueue snapshots, {
    RecordIds Function() recordIds = testRecordIds,
    Duration? trashWindow,
    Transactor? transactor,
    HeldNoteVersionRepository? heldVersions,
    BlobService? Function()? blobService,
    Logger? noteLogger,
  }) {
    final shared = transactor ?? DatabaseTransactor(database);
    final gateway = RecordGateway(snapshots, transactor: shared);
    final blobStore = BlobStore(
      repository: BlobRepository(database),
      bytes: InMemoryBlobBytes(),
    );
    final signedInBlobs = BlobService(
      envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
      store: blobStore,
      transport: UnreachableBlobServer(),
    );

    final settings = SettingsService(
      repository: SettingsRepository(database),
      gateway: gateway,
      transactor: shared,
    );
    final notes = NoteService(
      notes: NoteRepository(database),
      documents: DocumentRepository(database),
      heldVersions: heldVersions ?? HeldNoteVersionRepository(database),
      gateway: gateway,
      transactor: shared,
      blobStore: blobStore,
      trashWindow: () => trashWindow ?? settings.current.trashWindow,
      blobService: blobService ?? () => signedInBlobs,
      logger: noteLogger,
    );
    final labels = LabelService(
      repository: LabelRepository(database),
      notes: notes,
      gateway: gateway,
      transactor: shared,
    );
    final devices = DeviceNameService(
      repository: DeviceNameRepository(database),
      gateway: gateway,
      transactor: shared,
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
      transactor: shared,
      blobStore: blobStore,
      blobService: signedInBlobs,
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
    required this.blobStore,
    required this.blobService,
    required this.gateway,
    required this.beforeFirstPull,
    required this.settings,
    required this.notes,
    required this.labels,
    required this.devices,
  });

  final Transactor transactor;

  /// The attachment cache, over bytes that never reach a filesystem, and the
  /// one the note service queues its deletes in -- as `app.dart` hands one
  /// store to both modules. The sync module needs one whether or not the
  /// test is about attachments.
  final BlobStore blobStore;

  /// The attachment pipeline over [blobStore], with the account's test keys.
  ///
  /// Its server fails every call: nothing these services do with an
  /// attachment may reach one.
  final BlobService blobService;

  final RecordGateway gateway;
  final BeforeFirstPull beforeFirstPull;
  final SettingsService settings;
  final NoteService notes;
  final LabelService labels;
  final DeviceNameService devices;

  /// Ends the one subscription these services hold, the way `SettingsModule`
  /// does.
  ///
  /// A plain VM test can leave it standing -- closing the database ends it --
  /// but a widget test cannot: under `FakeAsync` the query stream's cleanup
  /// runs on a timer nobody elapses after the test body, and `close()` waits
  /// on it forever. `testWithHarness`'s teardown calls this while the clock
  /// is still being pumped.
  void dispose() => settings.dispose();
}
