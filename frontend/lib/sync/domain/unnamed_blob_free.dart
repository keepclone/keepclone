import 'package:logging/logging.dart';

import '../../core/transactor.dart';
import 'blob_store.dart';
import 'record_gateway.dart';

/// Takes off this device the blobs no record on it names any more, of those
/// the server already holds.
///
/// The other half of every device keeping a full copy of the account's
/// attachments: the transfer pass downloads what the notes name, and this
/// lets go of what they stopped naming -- a picture another device removed,
/// once its edit has arrived here
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §8).
///
/// **Not a delete.** Nothing is sent to the server and no delete is queued:
/// the device whose act removed the picture owes that (§5). So a wrong free
/// costs a download and never a picture -- everything it may take is on the
/// server, a record this device cannot read and a queued fork branch
/// included.
///
/// **A pending blob is never freed**, named or not. The picker seals before
/// it writes the entry naming its picture and a copy seals before the
/// transaction that names its pictures, so "pending and named by nothing" is
/// briefly true of a picture about to be named, and until the server holds
/// it this device holds the only copy. The launch drops the pending ones a
/// process died holding, before anything can seal (`UnnamedBlobDrop`).
class UnnamedBlobFree {
  UnnamedBlobFree({
    required BlobStore blobStore,
    required RecordGateway recordGateway,
    required Transactor transactor,
    Logger? logger,
  }) : _blobs = blobStore,
       _gateway = recordGateway,
       _transactor = transactor,
       _logger = logger ?? Logger('UnnamedBlobFree');

  final BlobStore _blobs;
  final RecordGateway _gateway;
  final Transactor _transactor;
  final Logger _logger;

  /// Frees every confirmed blob no record names: the rows in one transaction
  /// with the question, the bytes once it has committed.
  ///
  /// **The names are asked inside that transaction, never taken from the
  /// caller.** A write naming a picture between a caller's read and the free
  /// -- a conflict copy taking over a picture the pull just took off its
  /// note -- has either committed before the question or waits for the
  /// commit, so it cannot lose its picture. The candidates are read in there
  /// too, so a store waits rather than landing between the read and the
  /// forget. The bytes go after it, through [BlobStore.removeBytes], which
  /// leaves them where a store named the address again meanwhile.
  ///
  /// Nothing is forgotten once [cancelled] answers true. Rows already
  /// forgotten still lose their bytes: that writes nothing of the account's
  /// back, and bytes with no row are bytes nothing ever finds again.
  ///
  /// Never throws. A free that fails leaves the blobs where they are, where
  /// they cost disk and nothing else, and the next pass tries again.
  Future<void> run({required bool Function() cancelled}) async {
    if (cancelled()) return;
    try {
      final freed = await _transactor.run(() => _forgetUnnamed(cancelled));
      for (final ciphertextHash in freed) {
        await _blobs.removeBytes(ciphertextHash);
      }
      if (freed.isEmpty) return;
      _logger.info('freed ${freed.length} blob(s) no record names');
    } on Object catch (error, stackTrace) {
      _logger.severe('could not free unnamed blobs', error, stackTrace);
    }
  }

  Future<Set<String>> _forgetUnnamed(bool Function() cancelled) async {
    final confirmed = await _blobs.confirmedAddresses();
    if (confirmed.isEmpty) return const {};
    final unnamed = confirmed.difference(
      await _gateway.addressesNamedAmong(confirmed),
    );
    if (unnamed.isEmpty || cancelled()) return const {};
    for (final ciphertextHash in unnamed) {
      await _blobs.forgetConfirmed(ciphertextHash);
    }
    return unnamed;
  }
}
