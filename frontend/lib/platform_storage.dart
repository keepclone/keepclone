/// Where this build keeps what the account owns: the executor `AppDatabase`
/// runs on, and the bytes behind the `BlobBytes` port.
///
/// Two functions, and one place that decides which half answers them:
///
/// ```dart
/// Future<QueryExecutor> openDatabaseExecutor();
/// Future<BlobBytes> openBlobBytes(AppDatabase database);
/// ```
///
/// Native is the default half, so a VM test, an Android build and a Linux
/// build keep exactly what they had when the database resolved its own file;
/// the web half is taken when `dart:js_interop` is there, which is the
/// browser and nothing else
/// (`doc/adr/0037-web-is-a-supported-target.md`).
///
/// It lives beside `main.dart` rather than under `database/` because the
/// question is the composition root's: what this platform can offer is not
/// something the schema, or a slice, gets an opinion about.
library;

export 'platform_storage_native.dart'
    if (dart.library.js_interop) 'platform_storage_web.dart';
