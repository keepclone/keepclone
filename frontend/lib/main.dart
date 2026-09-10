import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'auth/data/database_local_account_data.dart';
import 'auth/data/keyring_store.dart';
import 'auth/data/session_store.dart';
import 'auth/domain/keyring_vault.dart';
import 'core/crypto/crypto_suite.dart';
import 'core/database/key_value_table.dart';
import 'core/logging/app_logger.dart';
import 'database/app_database.dart';
import 'settings/data/device_preferences.dart';
import 'settings/domain/device_preferences_service.dart';
import 'sync/data/file_blob_bytes.dart';
import 'sync/data/snapshot_queue.dart';
import 'sync/domain/record_ids.dart';
import 'auth/domain/auth_service.dart';
import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setupAppLogging();

  final database = AppDatabase();
  final deviceId = await _loadOrCreateDeviceId(database);
  final cryptoSuite = Aead1CryptoSuite();

  // Restored before `runApp` so a returning user never sees the sign-in gate
  // flash past.
  final authService = AuthService(
    sessionStore: const SecureSessionStore(),
    keyringStore: const SecureKeyringStore(),
    keyringVault: KeyringVault(cryptoSuite),
    localAccountData: DatabaseLocalAccountData(database),
    deviceId: deviceId,
  );
  await authService.restore();

  // Every feature feeds one queue: notes, the label set, device names and
  // settings are all records, so there is exactly one place that decides when
  // a version of any of them is worth taking. It is built here rather than in
  // a module because it belongs to none of them and outlives all of them.
  final snapshotQueue = SnapshotQueue(database);

  // Attachment bytes are files, and where this installation puts them is
  // resolved here for the reason the database's own file is: `path_provider`
  // answers asynchronously and belongs to nobody's slice
  // (`sync/data/file_blob_bytes.dart`).
  final blobBytes = FileBlobBytes(await _blobDirectory());

  // Read before `runApp` for the reason the session is: a theme resolved
  // after the first frame would paint the system's answer and then correct
  // itself, which reads as a flash of the wrong screen.
  final devicePreferencesService = DevicePreferencesService(
    DevicePreferences(database),
  );
  final themeMode = await devicePreferencesService.themeMode();

  // The features are not assembled here: their modules are built by `App`,
  // which is also what disposes them, and the sync stack among them needs a
  // server address and token that only exist once someone has signed in.
  runApp(
    App(
      database: database,
      cryptoSuite: cryptoSuite,
      snapshotQueue: snapshotQueue,
      blobBytes: blobBytes,
      authService: authService,
      recordIds: () => _recordIdsOf(authService),
      devicePreferencesService: devicePreferencesService,
      initialThemeMode: themeMode,
    ),
  );
}

/// Where this installation keeps attachment bytes.
///
/// Beside `keepclone.sqlite` rather than in the cache directory: a blob this
/// device attached and has not delivered is the only copy there is, and a
/// platform is free to empty a cache whenever it likes.
Future<Directory> _blobDirectory() async {
  final support = await getApplicationSupportDirectory();
  return Directory(p.join(support.path, 'blobs'));
}

/// The account's derived record ids, resolved when something asks for one.
///
/// Late rather than eager because the modules are built at startup and the
/// keys arrive at sign-in. Nothing signed out has a record to push or fetch,
/// so reaching here without a keyring is a wiring mistake and says so rather
/// than quietly deriving ids from nothing.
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
