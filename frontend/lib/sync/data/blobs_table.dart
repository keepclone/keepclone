import 'package:drift/drift.dart';

/// One attachment this device holds, and what is known about where it also
/// is (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
///
/// The row is the index; the bytes are behind `BlobBytes` and never in a
/// column. A blob is up to 10 MiB and immutable, so putting it in SQLite
/// would put it in every query plan that touches this table for no gain.
///
/// **Nothing evicts a row.** The account's reference set caps how many there
/// can be, so the cache cannot grow past what the account holds, and a budget
/// can be added later without changing anything here.
@DataClassName('BlobRow')
class Blobs extends Table {
  /// SHA-256 of the sealed byte string, which is this blob's address on the
  /// server and what a note record names it by.
  TextColumn get ciphertextHash => text()();

  /// The size of the sealed byte string, so the account's local total can be
  /// answered without reading a blob.
  IntColumn get sizeBytes => integer()();

  DateTimeColumn get storedAt => dateTime()();

  /// When the server confirmed it holds these bytes, and null until it has.
  ///
  /// Null is the pending set: a blob this device attached and has not
  /// delivered is one this device holds the only copy of, so it is uploaded
  /// again on every flush until this is written. A blob put *back* to null is
  /// uploaded again rather than treated as lost, which is how the collection
  /// sweep acts on a blob the account turns out no longer to hold.
  DateTimeColumn get uploadedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {ciphertextHash};
}
