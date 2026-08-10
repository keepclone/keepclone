import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/module.dart';
import '../core/transactor.dart';
import '../database/app_database.dart';
import '../sync/data/snapshot_queue.dart';
import '../sync/domain/record_ids.dart';
import 'data/settings_repository.dart';
import 'domain/settings_service.dart';

/// The settings feature, as one thing
/// (`doc/adr/0022-features-are-modules.md`).
///
/// The smallest module in the app, and the first one built: the other three
/// features read the account's pointers through [settingsService], so it has
/// to exist before any of them.
class SettingsModule implements Module {
  SettingsModule({
    required AppDatabase database,
    required SnapshotQueue snapshotQueue,
    required Transactor transactor,
    required RecordIds Function() recordIds,
  }) : settingsService = SettingsService(
         repository: SettingsRepository(database),
         snapshots: snapshotQueue,
         transactor: transactor,
         recordIds: recordIds,
       );

  /// This feature's whole API. The repository stays inside.
  final SettingsService settingsService;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<SettingsService>.value(value: settingsService),
  ];

  /// Nothing to release: a settings row holds no timer, no subscription and
  /// no socket.
  @override
  void dispose() {}
}
