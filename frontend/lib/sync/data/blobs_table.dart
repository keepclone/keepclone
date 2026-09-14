import 'package:drift/drift.dart';

/// One attachment this device holds, and what is known about where it also
/// is (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
///
/// The row is the index; the bytes are behind `BlobBytes` and never in a
/// column. A blob is up to 10 MiB and immutable, so putting it in SQLite
/// would put it in every query plan that touches this table for no gain.
///
/// **Nothing evicts a row a note still names.** A row goes when this device
/// deletes the blob -- a picture taken off its note, or a note leaving the
/// device (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
/// The bytes of a picture deleted on another device stay until something
/// frees what no note names, which is later work.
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
  /// again on every flush until this is written. A picture removed before it
  /// was delivered takes its row with it, which is what takes it out of the
  /// pending set: its bytes are owed a delete, never an upload.
  DateTimeColumn get uploadedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {ciphertextHash};
}
