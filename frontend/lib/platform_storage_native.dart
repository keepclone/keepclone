import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'database/app_database.dart';
import 'sync/data/file_blob_bytes.dart';
import 'sync/domain/blob_bytes.dart';

const String _databaseFile = 'keepclone.sqlite';
const String _blobDirectory = 'blobs';

/// The database file this installation writes, opened on a background
/// isolate.
///
/// Inside a [LazyDatabase] because that is the shape
/// `NativeDatabase.createInBackground` is documented in, and because an
/// executor is a thing to open rather than a thing already open. It buys no
/// startup time: the bootstrap reads a row out of this database and asks
/// `path_provider` for the blob directory before `runApp`, so both answers
/// are in by the first frame either way.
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

/// Nothing to prove. A file that will not open here is a broken install and
/// fails the way it always did; the web half has the case where storage
/// opens and then answers nothing.
Future<void> ensureStorageAnswers(AppDatabase database) async {}

/// Nothing to ask for. A directory the platform gave this installation is
/// not a thing the platform takes back while the app is away, which is the
/// difference between a device and an origin.
Future<void> askToKeepStorage() async {}
