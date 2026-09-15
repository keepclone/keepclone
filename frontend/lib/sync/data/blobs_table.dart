import 'package:drift/drift.dart';

/// One attachment this device holds, and what is known about where it also
/// is (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
///
/// The row is the index; the bytes are behind `BlobBytes` and never in a
/// column of *this* table. A blob is up to 10 MiB and immutable, so putting
/// it here would put it in every query plan that touches these rows for no
/// gain. Where they actually sit is the platform's answer: a file per address
/// on a device, a row in `blob_contents` in a browser, which has no
/// filesystem (`blob_contents_table.dart`).
///
/// **A row a record still names stays.** A row goes when this device deletes
/// the blob -- a picture taken off its note, or a note leaving the device
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5) -- and when
/// the transfer pass frees a confirmed blob no record names any more, such as
/// a picture another device removed (`UnnamedBlobFree`, §8).
@DataClassName('BlobRow')
class Blobs extends Table {
  /// SHA-256 of the sealed byte string, which is this blob's address on the
  /// server and what a note record names it by.
  TextColumn get ciphertextHash => text()();

  /// The size of the sealed byte string, so the account's local total can be
  /// answered without reading a blob.
  IntColumn get sizeBytes => integer()();

  DateTimeColumn get storedAt => dateTime()();

  /// When the server stopped needing these bytes from this device, and null
  /// until it has: it confirmed them, or refused them as deleted.
  ///
  /// Null is the pending set: a blob this device attached and has not
  /// delivered is one this device holds the only copy of, so it is uploaded
  /// again on every flush until this is written. A picture removed before it
  /// was delivered takes its row with it, which is what takes it out of the
  /// pending set: its bytes are owed a delete, never an upload. One the
  /// account refused as deleted keeps its row, so the free finds its bytes
  /// once no note names it.
  DateTimeColumn get uploadedAt => dateTime().nullable()();

  /// When the server last refused these bytes as past its per-blob limit,
  /// and null while nothing has.
  ///
  /// **Beside the pending set, never instead of it.** A refused blob stays
  /// pending -- this device still holds the only copy -- so the launch, the
  /// free and signing out go on treating it as pending, and only the
  /// transfer pass's choice of upload skips it. Nothing clears it on its own:
  /// "Sync now" clears every one once, and removing the picture takes the
  /// row with it.
  DateTimeColumn get refusedTooLargeAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {ciphertextHash};
}
