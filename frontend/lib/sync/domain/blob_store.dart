import 'dart:async';

import '../data/blob_repository.dart';
import 'blob_bytes.dart';

/// What this device holds: an attachment's bytes, the row that says the
/// device holds them, and the deletes it owes the server.
///
/// It is the only writer of the pair, which is what lets the ordering between
/// them be a property rather than a convention. It knows nothing about
/// sealing and nothing about the server: what arrives here is already a byte
/// string at an address.
///
/// **One for the whole app, never one per session.** A picture removed on
/// this device queues its delete here whether or not anybody is signed in,
/// and the notes domain and the sync stack have to be talking about the same
/// queue and the same remembered answers.
class BlobStore {
  BlobStore({required BlobRepository repository, required BlobBytes bytes})
    : _repository = repository,
      _bytes = bytes;

  final BlobRepository _repository;
  final BlobBytes _bytes;

  /// Addresses the account has said are deleted, since this process started.
  ///
  /// **In memory, and it never shrinks.** A deleted address stays refused on
  /// the server, so an answer once given is never wrong later, and a durable
  /// table would need a rule for when a row may go. A restart asks once more
  /// per picture and is told again.
  final Set<String> _deletedOnAccount = {};

  final StreamController<void> _deletedOnAccountGrew =
      StreamController<void>.broadcast();

  /// Keeps a blob this device sealed, pending upload.
  ///
  /// Until the server confirms it, this device holds the only copy -- which
  /// is why the row goes in with no `uploadedAt` and every flush tries again
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  Future<void> storeAttached({
    required String ciphertextHash,
    required List<int> bytes,
  }) => _store(ciphertextHash: ciphertextHash, bytes: bytes, uploadedAt: null);

  /// Keeps a blob the server just handed back, already confirmed.
  ///
  /// The server holding it is what the download proved, so it never enters
  /// the pending set.
  Future<void> storeFetched({
    required String ciphertextHash,
    required List<int> bytes,
  }) => _store(
    ciphertextHash: ciphertextHash,
    bytes: bytes,
    uploadedAt: DateTime.now(),
  );

  Future<List<int>?> bytesOf(String ciphertextHash) =>
      _bytes.read(ciphertextHash);

  /// Every blob the server has not confirmed, oldest first.
  Future<List<String>> pendingUploads() => _repository.pendingUploads();

  /// Records that the server holds a blob, taking it out of the pending set.
  Future<void> confirmUploaded(String ciphertextHash) =>
      _repository.setUploadedAt(ciphertextHash, DateTime.now());

  /// Owes the server a delete of [ciphertextHash], and stops holding it.
  ///
  /// **Runs in the caller's transaction**, which is the one that took the
  /// last entry naming the address off its note: the drop and the debt it
  /// creates commit together, or neither does. It writes rows and nothing
  /// else. The bytes and the network belong to the flush's delete pass
  /// ([removeHeld]), because neither is something a database transaction
  /// should wait on.
  ///
  /// The row goes now. A picture removed before it was delivered therefore
  /// leaves the pending set in the same commit, so its bytes are never
  /// uploaded and the outbox gate stops holding a note for them.
  Future<void> queueDelete(String ciphertextHash) async {
    await _repository.queueDelete(ciphertextHash);
    await _repository.forget(ciphertextHash);
  }

  /// Every address this device owes the server a delete of.
  Future<List<String>> queuedDeletes() => _repository.queuedDeletes();

  /// How many deletes this device owes the server.
  Future<int> queuedDeleteCount() => _repository.queuedDeleteCount();

  /// Removes what this device holds at [ciphertextHash]: the row, then the
  /// bytes.
  ///
  /// **The row goes before the bytes**, the mirror of [_store]: a row whose
  /// bytes are absent is an index that lies, and an orphaned byte string is
  /// harmless. The row is normally gone already ([queueDelete]); forgetting
  /// it again covers a download that stored the picture after it was
  /// removed.
  Future<void> removeHeld(String ciphertextHash) async {
    await _repository.forget(ciphertextHash);
    await _bytes.remove(ciphertextHash);
  }

  /// Settles a queued delete, once the server has answered for it.
  Future<void> settleDelete(String ciphertextHash) =>
      _repository.forgetQueuedDelete(ciphertextHash);

  /// Remembers that the account said [ciphertextHash] is deleted.
  void rememberDeletedOnAccount(String ciphertextHash) {
    if (!_deletedOnAccount.add(ciphertextHash)) return;
    _deletedOnAccountGrew.add(null);
  }

  /// Whether the account has said [ciphertextHash] is deleted.
  bool isDeletedOnAccount(String ciphertextHash) =>
      _deletedOnAccount.contains(ciphertextHash);

  /// Fires each time the account says another address is deleted, and
  /// carries nothing: a listener asks [isDeletedOnAccount] when it hears,
  /// which is never older than the news that woke it.
  Stream<void> get deletedOnAccountGrew => _deletedOnAccountGrew.stream;

  /// **The bytes go in before the row.** An orphaned byte string is harmless
  /// -- nothing reads it and the next store at that address overwrites it --
  /// where a row whose bytes are absent is an index that lies, and every
  /// reader downstream trusts the row.
  Future<void> _store({
    required String ciphertextHash,
    required List<int> bytes,
    required DateTime? uploadedAt,
  }) async {
    await _bytes.write(ciphertextHash, bytes);
    await _repository.upsert(
      ciphertextHash: ciphertextHash,
      sizeBytes: bytes.length,
      storedAt: DateTime.now(),
      uploadedAt: uploadedAt,
    );
  }
}
