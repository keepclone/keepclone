import 'package:drift/drift.dart';

/// The bytes of one attachment, for a build that has nowhere else to put
/// them.
///
/// A table of its own rather than a column on `blobs`: that row is the index
/// and is read by every transfer pass and by the free, so a column holding up
/// to 10 MiB would join all of those query plans, which is the reason
/// `blobs_table.dart` gives for keeping the bytes out of it. The reason
/// stands; only "in a file" turns out not to be the whole of where they go.
///
/// **Only the web build writes here.** A browser has no filesystem, so drift's
/// own storage is where the bytes live
/// (`doc/adr/0037-web-is-a-supported-target.md`); a device keeps a file per
/// address behind the same port (`file_blob_bytes.dart`), and this table
/// stays empty there.
@DataClassName('BlobContentRow')
class BlobContents extends Table {
  /// The blob's address -- SHA-256 of the sealed byte string, the same value
  /// the `blobs` row is keyed by.
  TextColumn get ciphertextHash => text()();

  /// The sealed byte string, whole. A blob is immutable at its address, so
  /// this is written once and only ever replaced by the identical bytes
  /// arriving a second time.
  BlobColumn get bytes => blob()();

  @override
  Set<Column> get primaryKey => {ciphertextHash};
}
