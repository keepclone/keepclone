import 'package:drift/drift.dart';

/// Blobs this device owes the server a delete of.
///
/// A row is written in the transaction that takes a picture off a note, or
/// forgets a note, for every address no note names any more
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5). The flush
/// sends the deletes first, and forgets a row once the server has answered
/// for it, so a delete this device could not send while offline goes out on
/// a later flush rather than being lost.
///
/// **Losing a row is losing the delete for good.** Nothing lists what the
/// account stores and nothing works out afterwards that a blob is named by no
/// note, so a row dropped before it was sent leaves its bytes counting
/// against the account forever. That is why signing out warns about these as
/// it warns about unsent edits.
///
/// **A table of its own, and not the purge ledger beside it.**
/// `PendingSnapshotPurges` is keyed by record and `seq`, and an address is
/// neither: a blob belongs to no record the server knows of and has no
/// version. The address is the whole row, because it is the whole of what
/// the delete needs.
@DataClassName('PendingBlobDeleteRow')
class PendingBlobDeletes extends Table {
  /// SHA-256 of the sealed byte string: the blob's address on the server.
  TextColumn get ciphertextHash => text()();

  @override
  Set<Column> get primaryKey => {ciphertextHash};
}
