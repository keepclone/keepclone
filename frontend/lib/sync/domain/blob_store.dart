import '../data/blob_repository.dart';
import 'blob_bytes.dart';

/// What this device holds: an attachment's bytes, and the row that says the
/// device holds them.
///
/// It is the only writer of the pair, which is what lets the ordering between
/// them be a property rather than a convention. It knows nothing about
/// sealing and nothing about the server: what arrives here is already a byte
/// string at an address.
class BlobStore {
  BlobStore({required BlobRepository repository, required BlobBytes bytes})
    : _repository = repository,
      _bytes = bytes;

  final BlobRepository _repository;
  final BlobBytes _bytes;

  /// Keeps a blob this device sealed, pending upload.
  ///
  /// Until the server confirms it, this device holds the only copy -- which
  /// is why the row goes in with no `uploadedAt` and every flush tries again
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  Future<void> storeAttached({
    required String ciphertextHash,
    required String plaintextHash,
    required List<int> bytes,
  }) => _store(
    ciphertextHash: ciphertextHash,
    plaintextHash: plaintextHash,
    bytes: bytes,
    uploadedAt: null,
  );

  /// Keeps a blob the server just handed back, already confirmed.
  ///
  /// The server holding it is what the download proved, so it never enters
  /// the pending set.
  Future<void> storeFetched({
    required String ciphertextHash,
    required String plaintextHash,
    required List<int> bytes,
  }) => _store(
    ciphertextHash: ciphertextHash,
    plaintextHash: plaintextHash,
    bytes: bytes,
    uploadedAt: DateTime.now(),
  );

  Future<List<int>?> bytesOf(String ciphertextHash) =>
      _bytes.read(ciphertextHash);

  /// The address this device already holds for these plaintext bytes, or null
  /// when it holds none.
  Future<String?> addressForPlaintext(String plaintextHash) =>
      _repository.addressForPlaintext(plaintextHash);

  /// Every blob the server has not confirmed, oldest first.
  Future<List<String>> pendingUploads() => _repository.pendingUploads();

  /// Which of [ciphertextHashes] this device holds bytes for.
  ///
  /// What the collection sweep's self-heal narrows itself to: a blob the
  /// account has lost can be put back only by the device that still has it,
  /// and asking here costs one query rather than a read per address.
  Future<Set<String>> heldAmong(Iterable<String> ciphertextHashes) =>
      _repository.heldAmong(ciphertextHashes);

  /// Records that the server holds a blob, taking it out of the pending set.
  Future<void> confirmUploaded(String ciphertextHash) =>
      _repository.setUploadedAt(ciphertextHash, DateTime.now());

  /// Puts a confirmed blob back into the pending set, so the next flush
  /// uploads it again.
  ///
  /// What a device does when it learns the account no longer holds a blob it
  /// attached: the bytes are still here, so the answer is a round trip rather
  /// than a lost image -- the residual race of ADR-0014 healing rather than
  /// being prevented. The collection sweep is what will call it.
  Future<void> returnToPending(String ciphertextHash) =>
      _repository.setUploadedAt(ciphertextHash, null);

  /// **The bytes go in before the row.** An orphaned byte string is harmless
  /// -- nothing reads it and the next store at that address overwrites it --
  /// where a row whose bytes are absent is an index that lies, and every
  /// reader downstream trusts the row.
  Future<void> _store({
    required String ciphertextHash,
    required String plaintextHash,
    required List<int> bytes,
    required DateTime? uploadedAt,
  }) async {
    await _bytes.write(ciphertextHash, bytes);
    await _repository.upsert(
      ciphertextHash: ciphertextHash,
      plaintextHash: plaintextHash,
      sizeBytes: bytes.length,
      storedAt: DateTime.now(),
      uploadedAt: uploadedAt,
    );
  }
}
