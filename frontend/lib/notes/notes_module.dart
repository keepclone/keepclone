import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/module.dart';
import '../core/transactor.dart';
import '../database/app_database.dart';
import '../settings/domain/settings_service.dart';
import '../sync/domain/blob_service.dart';
import '../sync/domain/blob_store.dart';
import '../sync/domain/record_gateway.dart';
import 'data/device_image_source.dart';
import 'data/document_repository.dart';
import 'data/held_note_version_repository.dart';
import 'data/label_repository.dart';
import 'data/note_repository.dart';
import 'domain/label_service.dart';
import 'domain/labels_record_handler.dart';
import 'domain/note_image_source.dart';
import 'domain/note_record_handler.dart';
import 'domain/note_service.dart';

/// The notes feature, as one thing
/// (`doc/adr/0022-features-are-modules.md`).
///
/// Two services rather than one: a label outlives the notes carrying it and
/// is edited from its own screen, so it is a domain of its own. Notes and
/// documents are not — they travel as one record
/// (`doc/adr/0011-one-snapshot-per-note.md`) and no caller wants one without
/// the other.
///
/// Two services means two record kinds, and therefore two handlers: this is
/// the only module that registers more than one
/// (`doc/adr/0023-records-route-to-their-domain.md`).
class NotesModule implements Module {
  /// [blobService] is asked for the account's attachment pipeline when a copy
  /// needs a picture sealed again. Asked, because the pipeline belongs to one
  /// session and is built after this module, by the sync module.
  ///
  /// [blobStore] is handed over, because it is not per-session: it is the
  /// one the sync module sends the deletes from, so a picture removed here
  /// is a delete that module owes.
  NotesModule({
    required AppDatabase database,
    required RecordGateway recordGateway,
    required Transactor transactor,
    required SettingsService settingsService,
    required BlobStore blobStore,
    required BlobService? Function() blobService,
  }) : noteService = NoteService(
         notes: NoteRepository(database),
         documents: DocumentRepository(database),
         heldVersions: HeldNoteVersionRepository(database),
         gateway: recordGateway,
         transactor: transactor,
         blobStore: blobStore,
         // Read at each purge rather than captured, so a window changed on
         // this device or another one takes effect without rebuilding
         // anything.
         trashWindow: () => settingsService.current.trashWindow,
         blobService: blobService,
       ) {
    // In the body rather than beside `noteService`: purging a label reaches
    // notes through the note service, so one has to exist before the other.
    // The dependency runs one way only -- nothing in the note domain holds a
    // label service -- so there is no cycle to break.
    labelService = LabelService(
      repository: LabelRepository(database),
      notes: noteService,
      gateway: recordGateway,
      transactor: transactor,
    );
    final notes = NoteRecordHandler(notes: noteService);
    final labels = LabelsRecordHandler(settings: settingsService);
    recordGateway.register(notes);
    recordGateway.register(labels);
    _unbind = [
      notes.bind(
        apply: noteService.applyRemote,
        assemble: noteService.snapshot,
      ),
      labels.bind(
        apply: (recordId, payload) => labelService.applyRemote(payload),
        assemble: (_) async => labelService.snapshot(),
      ),
    ];
  }

  final NoteService noteService;
  late final LabelService labelService;

  /// Where a picture comes into a note from.
  ///
  /// Built here and published as its port, so that the only file naming the
  /// picker plugin is the adapter itself. It holds no state and nothing to
  /// dispose: a pick is a question asked of the device and answered in bytes.
  final NoteImageSource imageSource = DeviceImageSource();

  /// What the two bindings undo.
  ///
  /// Held here rather than by the services: after the service layer landed,
  /// nothing in this feature has a lifetime of its own, and a module disposes
  /// what its constructor built (`core/module.dart`).
  late final List<void Function()> _unbind;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<NoteService>.value(value: noteService),
    Provider<LabelService>.value(value: labelService),
    Provider<NoteImageSource>.value(value: imageSource),
  ];

  /// The bindings, and the notice the note service publishes. The editor's
  /// own session holds the only other thing in this feature with a lifetime,
  /// and `NoteEditorScreen` disposes it.
  @override
  void dispose() {
    for (final unbind in _unbind) {
      unbind();
    }
    noteService.dispose();
  }
}
