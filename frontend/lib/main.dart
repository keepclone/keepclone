import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'auth/data/database_local_account_data.dart';
import 'auth/data/keyring_store.dart';
import 'auth/data/session_store.dart';
import 'auth/domain/keyring_vault.dart';
import 'auth/presentation/default_server_url_native.dart'
    if (dart.library.js_interop) 'auth/presentation/default_server_url_web.dart';
import 'core/bundled_font_licence.dart';
import 'core/crypto/crypto_suite.dart';
import 'core/database/key_value_table.dart';
import 'core/logging/app_logger.dart';
import 'database/app_database.dart';
import 'platform_storage.dart';
import 'settings/data/device_preferences.dart';
import 'settings/domain/device_preferences_service.dart';
import 'storage_unavailable.dart';
import 'sync/data/snapshot_queue.dart';
import 'sync/domain/record_ids.dart';
import 'auth/domain/auth_service.dart';
import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setupAppLogging();
  registerBundledFontLicence();

  // A browser can have nowhere to keep an account: site data switched off, a
  // private window, an asset the server did not hand over. Running on a
  // database that forgets everything would make every edit look saved and
  // none of them be, so the app does not start and says why instead
  // (`storage_unavailable.dart`). Opening is asked separately from working
  // because on the web the two are: see `platform_storage.dart`.
  final AppDatabase database;
  try {
    database = AppDatabase(await openDatabaseExecutor());
    await ensureStorageAnswers(database);
  } on StorageUnavailable catch (failure) {
    runApp(StorageUnavailableApp(reason: failure.reason));
    return;
  }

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

  // Only from a launch that already has an account in it, and so never from
  // the sign-in gate: where the browser puts a permission prompt behind this,
  // one raised over an origin holding nothing is a question about nothing.
  // Not awaited, because no path here turns on the answer
  // (`platform_storage.dart`).
  if (authService.session.value != null) {
    unawaited(askToKeepStorage());
  }

  // Every feature feeds one queue: notes, the label set, device names and
  // settings are all records, so there is exactly one place that decides when
  // a version of any of them is worth taking. It is built here rather than in
  // a module because it belongs to none of them and outlives all of them.
  final snapshotQueue = SnapshotQueue(database);

  // Where attachment bytes sit is a platform question, and it is asked here
  // for the reason the executor above is: a directory on a device, a table in
  // the same database in a browser, and the pipeline above the port never
  // learns which (`platform_storage.dart`).
  final blobBytes = await openBlobBytes(database);

  // Read before `runApp` for the reason the session is: a theme resolved
  // after the first frame would paint the system's answer and then correct
  // itself, which reads as a flash of the wrong screen.
  final devicePreferencesService = DevicePreferencesService(
    DevicePreferences(database),
  );
  final themeMode = await devicePreferencesService.themeMode();

  // Asked here for the reason the executor above is: which address this
  // build can offer is a platform question, and a browser answers it by
  // fetching a file the image that served it wrote
  // (`auth/presentation/default_server_url_web.dart`). Before `runApp`, so
  // the enrolment screen is never rebuilt out from under someone typing.
  final defaultServerUrl = await defaultServerUrlForThisBuild();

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
      defaultServerUrl: defaultServerUrl,
    ),
  );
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
