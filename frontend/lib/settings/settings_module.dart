import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/module.dart';
import '../core/transactor.dart';
import '../database/app_database.dart';
import '../sync/domain/record_gateway.dart';
import '../sync/domain/record_ids.dart';
import 'data/device_preferences.dart';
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
    required this.devicePreferences,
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

  /// What this installation prefers, as opposed to what the account settled.
  ///
  /// Built in `main.dart` rather than here, because the theme has to be read
  /// before the first frame and this module is constructed inside it.
  final DevicePreferences devicePreferences;

  late final void Function() _unbind;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<SettingsService>.value(value: settingsService),
    Provider<DevicePreferences>.value(value: devicePreferences),
  ];

  /// The binding, and the service's own subscription to the row it publishes.
  @override
  void dispose() {
    _unbind();
    settingsService.dispose();
  }
}
