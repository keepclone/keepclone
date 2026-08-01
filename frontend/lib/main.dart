import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'auth/data/session_store.dart';
import 'core/logging/app_logger.dart';
import 'database/app_database.dart';
import 'notes/data/document_repository.dart';
import 'notes/data/label_repository.dart';
import 'notes/data/note_repository.dart';
import 'settings/data/settings_repository.dart';
import 'sync/data/snapshot_queue.dart';
import 'sync/data/sync_repository.dart';
import 'sync/domain/record_ids.dart';
import 'auth/domain/auth_service.dart';
import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setupAppLogging();

  final database = AppDatabase();
  final deviceId = await _loadOrCreateDeviceId(database);

  // Every repository feeds one queue: notes, the label set and settings are
  // all records, so there is exactly one place that decides when a version
  // of any of them is worth taking.
  final snapshotQueue = SnapshotQueue(database);
  final settingsRepository = SettingsRepository(
    database,
    snapshotQueue,
    recordIds: RecordIds.withPlaceholderMasterKey(),
  );
  final noteRepository = NoteRepository(database, snapshotQueue);
  final labelRepository = LabelRepository(
    database,
    snapshotQueue,
    settingsRepository,
  );
  final documentRepository = DocumentRepository(database, snapshotQueue);
  final syncRepository = SyncRepository(
    database,
    deviceId: deviceId,
    labelRepository: labelRepository,
    settingsRepository: settingsRepository,
  );

  // The sync stack is not built here: it needs a server address and token
  // that only exist once someone has signed in, so App constructs it after
  // the login gate.
  final authService = AuthService(
    sessionStore: const SecureSessionStore(),
    deviceId: deviceId,
  );
  await authService.restore();

  runApp(
    App(
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      documentRepository: documentRepository,
      syncRepository: syncRepository,
      settingsRepository: settingsRepository,
      authService: authService,
    ),
  );
}

const _deviceIdKey = 'device_id';

/// The device's stable identity, generated once and reused forever.
///
/// The same value is sent at login so the server can tell this installation
/// apart from the user's other devices. It no longer influences what `pull`
/// returns -- suppressing our own echo is this side's job now -- but it is
/// what the server advances a pull cursor against, which is what lets it
/// collect tombstones.
Future<String> _loadOrCreateDeviceId(AppDatabase database) async {
  final row = await (database.select(
    database.keyValueEntries,
  )..where((t) => t.key.equals(_deviceIdKey))).getSingleOrNull();
  if (row != null) return row.value;

  final deviceId = const Uuid().v4();
  await database
      .into(database.keyValueEntries)
      .insert(
        KeyValueEntriesCompanion.insert(key: _deviceIdKey, value: deviceId),
      );
  return deviceId;
}
