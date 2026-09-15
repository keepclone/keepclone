import 'dart:async';
import 'dart:js_interop';

import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:logging/logging.dart';
import 'package:web/web.dart' as web;

import 'database/app_database.dart';
import 'sync/data/database_blob_bytes.dart';
import 'sync/domain/blob_bytes.dart';

const String _databaseName = 'keepclone';

final _logger = Logger('PlatformStorage');

/// The database in this origin's own storage.
///
/// drift probes the browser and takes the best storage it finds -- the origin
/// private file system where it can, IndexedDB where it cannot, and memory
/// where neither is available. Which one it landed on is a fact about the
/// browser rather than a choice this app makes, so it is logged and nothing
/// here branches on it.
///
/// The two URIs are the release artefacts in `web/`, and they are pinned by
/// hand to the versions in `pubspec.lock`
/// (`frontend/doc/architecture/persistence.md`). They are relative, so the
/// build works wherever it is served from.
Future<QueryExecutor> openDatabaseExecutor() async {
  unawaited(_askToKeepThisOrigin());
  final opened = await WasmDatabase.open(
    databaseName: _databaseName,
    sqlite3Uri: Uri.parse('sqlite3.wasm'),
    driftWorkerUri: Uri.parse('drift_worker.js'),
  );
  _logger.info('storage: drift chose ${opened.chosenImplementation.name}');
  if (opened.missingFeatures.isNotEmpty) {
    final missing = opened.missingFeatures.map((it) => it.name).join(', ');
    _logger.info('storage: the browser is missing $missing');
  }
  return opened.resolvedExecutor;
}

/// Attachment bytes as rows in that same database.
///
/// One storage on the web: a second store beside it would be a second thing
/// for the browser to evict, for a cache that holds only what something drew
/// (`doc/adr/0037-web-is-a-supported-target.md`).
Future<BlobBytes> openBlobBytes(AppDatabase database) async =>
    DatabaseBlobBytes(database);

/// Asks the browser not to reclaim this origin, and does nothing with the
/// answer but write it down.
///
/// Storage here is the browser's to evict and a wiped origin is simply a new
/// device, which enrols again -- so there is nothing to tell the user and no
/// path that changes on the answer. Deliberately not awaited for that reason:
/// Chrome answers from a heuristic, while another browser may put a
/// permission prompt in front of it, and neither is worth holding the first
/// screen for.
Future<void> _askToKeepThisOrigin() async {
  try {
    final granted = await web.window.navigator.storage.persist().toDart;
    final answer = granted.toDart ? 'granted' : 'refused';
    _logger.info('storage: the browser $answer persistence for this origin');
  } catch (error) {
    _logger.warning('storage: could not ask for persistence', error);
  }
}
