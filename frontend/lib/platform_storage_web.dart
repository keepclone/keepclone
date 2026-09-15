/// The browser half of `platform_storage.dart`: a drift database in the
/// origin, attachment bytes as rows in it, and the ask that tries to keep
/// the origin from being evicted.
///
/// `package:web` is a direct dependency for that last one alone — the typed
/// bindings for `navigator.storage`. It is first-party Dart, it was already
/// in the lock as drift's own, and it compiles to nothing, so what it buys
/// is `dart:js_interop` calls written by hand not being here.
library;

import 'dart:js_interop';

import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:logging/logging.dart';
import 'package:web/web.dart' as web;

import 'database/app_database.dart';
import 'storage_unavailable.dart';
import 'sync/data/database_blob_bytes.dart';
import 'sync/domain/blob_bytes.dart';

const String _databaseName = 'keepclone';

/// The two release artefacts in `web/`, pinned by hand to the versions in
/// `pubspec.lock` (`frontend/doc/architecture/persistence.md`). Relative, so
/// the build works wherever it is served from.
const String _sqlite3Wasm = 'sqlite3.wasm';
const String _driftWorker = 'drift_worker.js';

final _logger = Logger('PlatformStorage');

/// The database in this origin's own storage.
///
/// drift probes the browser and takes the best storage it finds — the origin
/// private file system where it can, IndexedDB where it cannot, and memory
/// where neither is available. Which one it landed on is a fact about the
/// browser rather than a choice this app makes, so it is logged and nothing
/// here branches on it except the one question of whether it keeps anything.
///
/// Throws [StorageUnavailable] when the database cannot be opened at all, or
/// when what it opened would lose the account on reload. Starting on that
/// would be worse than not starting: every edit would look saved and none
/// would be.
Future<QueryExecutor> openDatabaseExecutor() async {
  final WasmDatabaseResult opened;
  try {
    opened = await WasmDatabase.open(
      databaseName: _databaseName,
      sqlite3Uri: Uri.parse(_sqlite3Wasm),
      driftWorkerUri: Uri.parse(_driftWorker),
    );
  } on Object catch (error, stackTrace) {
    _logger.severe('the web database would not open', error, stackTrace);
    throw const StorageUnavailable(_assetsAreWrong);
  }

  _logger.info('storage: drift chose ${opened.chosenImplementation.name}');
  if (opened.missingFeatures.isNotEmpty) {
    final missing = opened.missingFeatures.map((it) => it.name).join(', ');
    _logger.info('storage: the browser is missing $missing');
  }

  if (!browserStorageKeepsNotes(opened.chosenImplementation.name)) {
    // The connection is left as it is: what runs after this is the page that
    // stands in for the app, and it goes with the tab.
    _logger.severe('storage: this browser stores nothing, so nothing starts');
    throw const StorageUnavailable(
      'This browser is not letting the app store anything, so a note '
      'written here would be gone on the next reload.',
    );
  }
  return opened.resolvedExecutor;
}

/// Runs one statement, because opening is not using.
///
/// `WasmDatabase.open` answers before the worker has compiled anything, so a
/// `sqlite3.wasm` served as the wrong type — which is what a server does when
/// the file is not there and it answers with the page instead — opens
/// perfectly and fails on the first query. Without this that failure is an
/// exception out of `main` before `runApp`, which is a blank tab: the one
/// outcome the page below exists to replace.
///
/// Throws [StorageUnavailable]; the statement itself is the cheapest one
/// sqlite will answer.
Future<void> ensureStorageAnswers(AppDatabase database) async {
  try {
    await database.customSelect('select 1').get();
  } on Object catch (error, stackTrace) {
    _logger.severe(
      'the web database opened and will not answer',
      error,
      stackTrace,
    );
    throw const StorageUnavailable(_assetsAreWrong);
  }
}

/// What both failures come down to for a person reading the page: the two
/// files are not the ones this build expects, or are not being served.
const String _assetsAreWrong =
    'The app could not load the two files it keeps notes with. They are '
    'served from the same place as the app itself.';

/// Attachment bytes as rows in that same database.
///
/// One storage on the web: a second store beside it would be a second thing
/// for the browser to evict, for a cache that holds only what something drew
/// (`doc/adr/0037-web-is-a-supported-target.md`).
Future<BlobBytes> openBlobBytes(AppDatabase database) async =>
    DatabaseBlobBytes(database);

/// Asks the browser not to reclaim this origin.
///
/// `persisted()` first, because an origin the browser has already granted has
/// nothing to be asked and asking again is a prompt for nothing. The caller
/// asks only from a launch that already has an account in it
/// (`main.dart`): in a browser that puts a permission prompt behind this, one
/// raised over the sign-in gate would be a question about an empty origin.
///
/// The answer is logged and nothing turns on it. Storage here is the
/// browser's to evict and a wiped origin is a new device, which enrols again
/// (`doc/adr/0037-web-is-a-supported-target.md`).
Future<void> askToKeepStorage() async {
  try {
    final storage = web.window.navigator.storage;
    if ((await storage.persisted().toDart).toDart) {
      _logger.info('storage: this origin is already persistent');
      return;
    }
    final granted = (await storage.persist().toDart).toDart;
    final answer = granted ? 'granted' : 'refused';
    _logger.info('storage: the browser $answer persistence for this origin');
  } on Object catch (error) {
    _logger.warning('storage: could not ask for persistence', error);
  }
}
