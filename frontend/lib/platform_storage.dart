/// Where this build keeps what the account owns: the executor `AppDatabase`
/// runs on, the bytes behind the `BlobBytes` port, and whether the platform
/// has to be asked to hold on to either.
///
/// Three functions, and one place that decides which half answers them:
///
/// ```dart
/// Future<QueryExecutor> openDatabaseExecutor();
/// Future<void> ensureStorageAnswers(AppDatabase database);
/// Future<BlobBytes> openBlobBytes(AppDatabase database);
/// Future<void> askToKeepStorage();
/// ```
///
/// The first two throw `StorageUnavailable` where this platform has nowhere
/// the account would survive a reload, and `main.dart` shows a page instead
/// of the app when they do. They are two calls because on the web opening and
/// working are two events: the worker compiles its wasm on the first query,
/// so a `sqlite3.wasm` the server did not hand over opens cleanly and answers
/// nothing. A device proves nothing and does nothing here.
///
/// `askToKeepStorage` does nothing on a device and asks the browser for
/// persistent storage on the web.
///
/// Native answers unless `dart:js_interop` is there, which is the browser and
/// nothing else (`doc/adr/0037-web-is-a-supported-target.md`).
///
/// It lives beside `main.dart` rather than under `database/` because the
/// question is the composition root's: what this platform can offer is not
/// something the schema, or a slice, gets an opinion about.
library;

export 'platform_storage_native.dart'
    if (dart.library.js_interop) 'platform_storage_web.dart';
