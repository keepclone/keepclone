import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'auth/data/database_local_account_data.dart';
import 'auth/data/device_name_repository.dart';
import 'auth/data/keyring_store.dart';
import 'auth/data/session_store.dart';
import 'auth/domain/keyring_vault.dart';
import 'core/crypto/crypto_suite.dart';
import 'core/database/key_value_table.dart';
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
  final cryptoSuite = Aead1CryptoSuite();

  // Built before the repositories because they ask it for the account's keys,
  // and restored before `runApp` so a returning user never sees the sign-in
  // gate flash past.
  final authService = AuthService(
    sessionStore: const SecureSessionStore(),
    keyringStore: const SecureKeyringStore(),
    keyringVault: KeyringVault(cryptoSuite),
    localAccountData: DatabaseLocalAccountData(database),
    deviceId: deviceId,
  );
  await authService.restore();

  // Every repository feeds one queue: notes, the label set and settings are
  // all records, so there is exactly one place that decides when a version
  // of any of them is worth taking.
  final snapshotQueue = SnapshotQueue(database);
  final settingsRepository = SettingsRepository(
    database,
    snapshotQueue,
    recordIds: () => _recordIdsOf(authService),
  );
  final noteRepository = NoteRepository(database, snapshotQueue);
  final labelRepository = LabelRepository(
    database,
    snapshotQueue,
    settingsRepository,
  );
  final documentRepository = DocumentRepository(database, snapshotQueue);
  final deviceNameRepository = DeviceNameRepository(
    database,
    snapshotQueue,
    settingsRepository,
  );
  final syncRepository = SyncRepository(
    database,
    deviceId: deviceId,
    noteRepository: noteRepository,
    labelRepository: labelRepository,
    settingsRepository: settingsRepository,
    deviceNameRepository: deviceNameRepository,
  );

  // The sync stack is not built here: it needs a server address and token
  // that only exist once someone has signed in, so App constructs it after
  // the login gate.
  runApp(
    App(
      cryptoSuite: cryptoSuite,
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      documentRepository: documentRepository,
      syncRepository: syncRepository,
      settingsRepository: settingsRepository,
      deviceNameRepository: deviceNameRepository,
      snapshotQueue: snapshotQueue,
      authService: authService,
    ),
  );
}

/// The account's derived record ids, resolved when something asks for one.
///
/// Late rather than eager because the repositories are built at startup and
/// the keys arrive at sign-in. Nothing signed out has a record to push or
/// fetch, so reaching here without a keyring is a wiring mistake and says so
/// rather than quietly deriving ids from nothing.
RecordIds _recordIdsOf(AuthService authService) {
  final keyring = authService.keyring;
  if (keyring == null) {
    throw StateError('record ids need the account keys, and none are loaded');
  }
  return RecordIds.forAccount(keyring);
}

/// The device's stable identity, generated once and reused forever.
///
/// The same value is sent at enrolment so the server can tell this
/// installation apart from the user's other devices. It no longer influences what `pull`
/// returns -- suppressing our own echo is this side's job now -- but it is
/// what the server advances a pull cursor against, which is what lets it
/// collect tombstones.
Future<String> _loadOrCreateDeviceId(AppDatabase database) async {
  final row = await (database.select(
    database.keyValueEntries,
  )..where((t) => t.key.equals(deviceIdKey))).getSingleOrNull();
  if (row != null) return row.value;

  final deviceId = const Uuid().v4();
  await database
      .into(database.keyValueEntries)
      .insert(
        KeyValueEntriesCompanion.insert(key: deviceIdKey, value: deviceId),
      );
  return deviceId;
}
