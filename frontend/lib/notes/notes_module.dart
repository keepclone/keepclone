import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/module.dart';
import '../core/transactor.dart';
import '../database/app_database.dart';
import '../settings/domain/settings_service.dart';
import '../sync/data/snapshot_queue.dart';
import 'data/document_repository.dart';
import 'data/label_repository.dart';
import 'data/note_repository.dart';
import 'domain/label_service.dart';
import 'domain/note_service.dart';

/// The notes feature, as one thing
/// (`doc/adr/0022-features-are-modules.md`).
///
/// Two services rather than one: a label outlives the notes carrying it and
/// is edited from its own screen, so it is a domain of its own. Notes and
/// documents are not — they travel as one record
/// (`doc/adr/0011-one-snapshot-per-note.md`) and no caller wants one without
/// the other.
class NotesModule implements Module {
  NotesModule({
    required AppDatabase database,
    required SnapshotQueue snapshotQueue,
    required Transactor transactor,
    required SettingsService settingsService,
  }) : noteService = NoteService(
         notes: NoteRepository(database),
         documents: DocumentRepository(database),
         snapshots: snapshotQueue,
         transactor: transactor,
       ),
       labelService = LabelService(
         repository: LabelRepository(database),
         snapshots: snapshotQueue,
         transactor: transactor,
         settings: settingsService,
       );

  final NoteService noteService;
  final LabelService labelService;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<NoteService>.value(value: noteService),
    Provider<LabelService>.value(value: labelService),
  ];

  /// Nothing to release. The editor's own session holds the only thing in
  /// this feature with a lifetime, and `NoteEditorScreen` disposes it.
  @override
  void dispose() {}
}
