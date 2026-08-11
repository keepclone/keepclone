import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/module.dart';
import '../core/transactor.dart';
import '../database/app_database.dart';
import '../sync/domain/record_gateway.dart';
import '../sync/domain/record_ids.dart';
import 'data/settings_repository.dart';
import 'domain/settings_record_handler.dart';
import 'domain/settings_service.dart';

/// The settings feature, as one thing
/// (`doc/adr/0022-features-are-modules.md`).
///
/// The smallest module in the app, and the first one built: the other three
/// features find their records through the account's pointers, so this has to
/// exist before any of them.
class SettingsModule implements Module {
  SettingsModule({
    required AppDatabase database,
    required RecordGateway recordGateway,
    required Transactor transactor,
    required RecordIds Function() recordIds,
  }) : settingsService = SettingsService(
         repository: SettingsRepository(database),
         gateway: recordGateway,
         transactor: transactor,
       ) {
    final handler = SettingsRecordHandler(recordIds: recordIds);
    recordGateway.register(handler);
    _unbind = handler.bind(
      apply: (recordId, payload) => settingsService.applyRemote(payload),
      assemble: (_) => settingsService.snapshot(),
    );
  }

  /// This feature's whole API. The repository stays inside.
  final SettingsService settingsService;

  late final void Function() _unbind;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<SettingsService>.value(value: settingsService),
  ];

  /// Only the binding: a settings row holds no timer, no subscription and no
  /// socket.
  @override
  void dispose() => _unbind();
}
