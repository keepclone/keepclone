import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'database/app_database.dart';
import 'sync/data/file_blob_bytes.dart';
import 'sync/domain/blob_bytes.dart';

/// The database file this installation writes, opened on a background
/// isolate.
///
/// The resolution stays inside a [LazyDatabase] as it always did:
/// `path_provider` answers asynchronously, and doing it here rather than on
/// the first query would put a platform channel between `main` and the first
/// frame.
Future<QueryExecutor> openDatabaseExecutor() async => LazyDatabase(() async {
  final directory = await getApplicationSupportDirectory();
  return NativeDatabase.createInBackground(
    File(p.join(directory.path, _databaseFile)),
  );
});

/// Attachment bytes as one file per address, in a directory of their own.
///
/// Beside the database rather than in a cache directory: a blob this device
/// attached and has not delivered is the only copy there is, and a platform
/// is free to empty a cache whenever it likes.
///
/// [database] is what the web half needs and this one does not, which is the
/// price of one signature for both.
Future<BlobBytes> openBlobBytes(AppDatabase database) async {
  final support = await getApplicationSupportDirectory();
  return FileBlobBytes(Directory(p.join(support.path, _blobDirectory)));
}

const String _databaseFile = 'keepclone.sqlite';
const String _blobDirectory = 'blobs';
