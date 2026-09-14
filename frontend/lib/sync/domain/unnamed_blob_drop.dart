import 'package:logging/logging.dart';

import '../../core/transactor.dart';
import '../data/sync_repository.dart';
import 'blob_store.dart';
import 'record_gateway.dart';
import 'unreadable_record.dart';

/// Takes off this device, once per launch, the blobs a process sealed and
/// died before putting on anything.
///
/// A picture is sealed before the entry naming it is written -- the picker
/// seals and then attaches, a copy seals before the transaction that writes
/// it -- so a process killed in between leaves a pending blob nothing will
/// ever name. The transfer pass skips it for good, and nothing on the server
/// would ever find it again
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7).
///
/// **Nothing can seal in this launch until it has finished.** Only a
/// `BlobService` seals, a session's stack is what builds one, and
/// `SyncModule` assembles no session until the future of [run] completes
/// (`app.dart`). Whatever is pending when it reads was sealed by an earlier
/// process, nothing this process does can come to name it, and nothing this
/// process seals can be in what it drops.
///
/// **"Named" is wider here than for an upload.** A note row naming the
/// address keeps it, and so does a queued outbox row: on the fork path the
/// pull applies the account's version over the note before the gate finds
/// the fork, so a branch held as a conflict can be the only thing naming a
/// picture, until resolving it gives the picture to a copy. Confirmed blobs
/// are not this class's business.
class UnnamedBlobDrop {
  UnnamedBlobDrop({
    required BlobStore blobStore,
    required SyncRepository syncRepository,
    required RecordGateway recordGateway,
    required Transactor transactor,
    Logger? logger,
  }) : _blobs = blobStore,
       _syncRepository = syncRepository,
       _gateway = recordGateway,
       _transactor = transactor,
       _logger = logger ?? Logger('UnnamedBlobDrop');

  final BlobStore _blobs;
  final SyncRepository _syncRepository;
  final RecordGateway _gateway;
  final Transactor _transactor;
  final Logger _logger;

  /// Drops every pending blob nothing names: the rows in one transaction
  /// with the question, the bytes once it has committed.
  ///
  /// One transaction, so no write can name an address between the answer and
  /// the drop. The bytes after it, because a row whose bytes are absent is an
  /// index that lies, and a transaction does not wait on a filesystem.
  ///
  /// Never throws. A launch that cannot drop leaves the blobs pending, where
  /// they cost disk and nothing else, and the next launch tries again.
  Future<void> run() async {
    try {
      final dropped = await _transactor.run(_forgetUnnamed);
      for (final ciphertextHash in dropped) {
        await _blobs.removeBytes(ciphertextHash);
      }
      if (dropped.isEmpty) return;
      _logger.info('dropped ${dropped.length} blob(s) nothing ever named');
    } on Object catch (error, stackTrace) {
      _logger.severe('could not drop unnamed blobs', error, stackTrace);
    }
  }

  Future<Set<String>> _forgetUnnamed() async {
    final pending = (await _blobs.pendingUploads()).toSet();
    if (pending.isEmpty) return const {};
    final unnamed = pending.difference(
      await _gateway.addressesNamedAmong(pending),
    );
    if (unnamed.isEmpty) return const {};
    final queued = await _namedByQueuedRows(unnamed);
    if (queued == null) return const {};
    final dropped = unnamed.difference(queued);
    for (final ciphertextHash in dropped) {
      await _blobs.forgetPending(ciphertextHash);
    }
    return dropped;
  }

  /// Which of [ciphertextHashes] a queued outbox row names, or null when a
  /// row cannot be read.
  ///
  /// **An unreadable row keeps every blob.** What it names cannot be known,
  /// and the cost of guessing wrong is the only copy of a picture; the cost
  /// of keeping one is disk until a later launch can read the row.
  Future<Set<String>?> _namedByQueuedRows(Set<String> ciphertextHashes) async {
    final named = <String>{};
    for (final row in await _syncRepository.outboxRows()) {
      try {
        named.addAll(_gateway.blobsIn(row.contentJson));
      } on UnreadableRecord catch (error) {
        _logger.warning(
          'could not read what queued record ${row.recordId} names '
          '(${error.errorType}); no blob is dropped this launch',
        );
        return null;
      }
    }
    return named.intersection(ciphertextHashes);
  }
}
