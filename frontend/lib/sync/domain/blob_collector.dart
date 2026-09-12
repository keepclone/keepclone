import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import '../data/quarantine_repository.dart';
import '../data/sync_repository.dart';
import 'blob_reclaim.dart';
import 'blob_store.dart';
import 'blob_transport.dart';
import 'record_gateway.dart';

/// The default [BlobCollector.onSwept]: a sweep nobody is watching.
void _saysNothing(BlobReclaim reclaim) {}

/// Gets the account's storage back: removes the blobs no record references
/// any more, and re-uploads the ones a record references and the account has
/// lost (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
///
/// **Only a client can see which hashes are referenced**, because a record's
/// list is inside its ciphertext — so the client decides and the server
/// executes, the same division of labour as a note purge
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). The reference set
/// costs no blob bytes: every device pulls every record, each record carries
/// its own list, and locally that list is a relation.
///
/// **Five rails stand between a sweep and a deleted blob**, and this owns
/// three of them. Rails 3 and 4 are the server's and are already built.
///
/// ```text
/// 1  the pull drained          a device that is behind has an incomplete
///                              reference set
/// 2  nothing is set aside      a quarantined or held version's hashes are
///                              in a payload, invisible to the reference set
/// 3  observed seq is current   checked by the server, which also holds the
///                              account against allocating one
/// 4  the blob is not young     checked by the server; an upload consumes no
///                              seq, so rail 3 cannot see one
/// 5  the outbox is empty       a queued row is a payload frozen at flush
///                              time, so it can name a hash the domain
///                              tables no longer do
/// ```
///
/// **The rails gate the proposal only.** The self-heal runs on every sweep,
/// under every abstention, because re-uploading a blob is never destructive
/// and the device most likely to have lost one is the device in an odd state.
class BlobCollector {
  BlobCollector({
    required BlobTransport transport,
    required BlobStore store,
    required RecordGateway recordGateway,
    required QuarantineRepository quarantine,
    required SyncRepository syncRepository,
    Duration interval = const Duration(hours: 24),
    int proposalChunkSize = 200,
    DateTime Function() now = DateTime.now,
    void Function(BlobReclaim reclaim) onSwept = _saysNothing,
    Logger? logger,
  }) : _transport = transport,
       _store = store,
       _gateway = recordGateway,
       _quarantine = quarantine,
       _syncRepository = syncRepository,
       _interval = interval,
       _proposalChunkSize = proposalChunkSize,
       _now = now,
       _onSwept = onSwept,
       _logger = logger ?? Logger('BlobCollector');

  final BlobTransport _transport;
  final BlobStore _store;
  final RecordGateway _gateway;
  final QuarantineRepository _quarantine;
  final SyncRepository _syncRepository;

  /// How long after a sweep the next one is due.
  ///
  /// Daily, not per flush: an orphan costs storage and nothing else, so there
  /// is no hurry — and the listing is the one part of this that grows with the
  /// account (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  final Duration _interval;

  /// How many hashes one proposal names.
  ///
  /// An account with thousands of orphans would otherwise build a body the
  /// server refuses. A chunk refused under rail 3 ends the sweep and the rest
  /// waits for the next one, which is the same answer as a sibling writing
  /// halfway through.
  final int _proposalChunkSize;

  final DateTime Function() _now;
  final void Function(BlobReclaim reclaim) _onSwept;
  final Logger _logger;

  /// When this process last swept, or null while it has not.
  ///
  /// In memory rather than read from the durable row, and that is the cadence:
  /// **once per app run, then daily within that run**. A launch is the moment a
  /// device is most likely to have a stored set nobody has looked at, and a
  /// durable instant would skip it. The row exists so the sync screen can say
  /// what happened before the app was restarted, not to gate this.
  DateTime? _sweptAt;

  /// That a person asked for a sweep, so the next one ignores the cadence.
  ///
  /// A flag rather than a sweep of its own, because the two rails this class
  /// cannot answer for itself — did the pull drain, and at what `seq` — are
  /// facts of a flush. `SyncModule.reclaimNow` sets this and asks for a flush;
  /// the sweep inside that flush is the one with the facts.
  bool _askedFor = false;

  /// Makes the next sweep run whatever the cadence says.
  void reclaimOnNextSweep() => _askedFor = true;

  /// One sweep: heal what the account has lost, then propose what nothing
  /// references.
  ///
  /// [observedSeq] is the position the pull left the cursor at and
  /// [drained] whether it read the log whole — rails 3 and 1. A drained
  /// pull's cursor *is* `accounts.last_seq`, which is what makes the
  /// proposal's compare-and-swap free to satisfy.
  ///
  /// It does not throw for a server it cannot reach: being offline is an
  /// expected state, and a listing that fails ends the sweep having written
  /// nothing — including the cadence, so the next flush tries again. A refused
  /// *session* is not that, and goes on to end the flush.
  Future<void> sweep({required int observedSeq, required bool drained}) async {
    if (!_isDue()) return;

    final List<StoredBlob> stored;
    try {
      stored = await _transport.storedSet();
    } on SessionRejected {
      rethrow;
    } on ApiException catch (error) {
      _logger.info(
        'could not list what the account stores (${error.message}); the '
        'sweep will run again',
      );
      return;
    }

    // The listing worked, so this counts as a sweep whatever it goes on to
    // achieve -- `_record` at the end spends the cadence even on an
    // abstention. Without that, a device that can never satisfy rail 5 (one
    // permanently held outbox row) would list the account every five seconds.
    _askedFor = false;

    final referenced = await _gateway.referencedBlobs();
    await _heal(referenced: referenced, stored: stored);

    final freed = await _propose(
      referenced: referenced,
      stored: stored,
      observedSeq: observedSeq,
      drained: drained,
    );
    await _record(freed);
  }

  /// Whether the cadence lets this sweep run.
  ///
  /// A sweep somebody asked for always does. Otherwise the first one in this
  /// process does, and after that the interval decides.
  bool _isDue() {
    if (_askedFor) return true;
    final last = _sweptAt;
    if (last == null) return true;
    return !_now().toUtc().isBefore(last.add(_interval));
  }

  /// Re-pins every blob a record names, the account has lost and this device
  /// still holds, so the next flush uploads it again.
  ///
  /// The residual race of ADR-0014 healing rather than being prevented: a
  /// device that uploaded, went offline past the grace window and pushed
  /// afterwards finds its blob collected, and the cost is a round trip rather
  /// than an image.
  ///
  /// **Unconditional.** It runs under every abstention, because putting a blob
  /// back can only ever add one and a device in an odd state is the likeliest
  /// to be missing one.
  ///
  /// A referenced blob neither side holds cannot be healed. It is logged and
  /// left alone, and deliberately not pinned: a pending row whose bytes are
  /// gone would never drain.
  Future<void> _heal({
    required Set<String> referenced,
    required List<StoredBlob> stored,
  }) async {
    final missing = referenced.difference({
      for (final blob in stored) blob.ciphertextHash,
    });
    if (missing.isEmpty) return;

    final healable = await _store.heldAmong(missing);
    for (final ciphertextHash in healable) {
      await _store.returnToPending(ciphertextHash);
    }
    _logger.warning(
      'the account is missing ${missing.length} referenced blob(s); '
      '${healable.length} of them will be uploaded again from this device',
    );
  }

  /// Proposes what is stored and unreferenced, and answers with what that
  /// freed.
  ///
  /// Zero when the rails stop it, when there is nothing to propose, or when
  /// the account moved on under rail 3 — all three are sweeps that lost
  /// nothing, and the difference between them is a log line rather than a
  /// number on a screen.
  Future<int> _propose({
    required Set<String> referenced,
    required List<StoredBlob> stored,
    required int observedSeq,
    required bool drained,
  }) async {
    if (!await _mayPropose(drained: drained)) return 0;

    final orphans = stored
        .where((blob) => !referenced.contains(blob.ciphertextHash))
        .toList(growable: false);
    if (orphans.isEmpty) return 0;

    final sizes = {
      for (final blob in orphans) blob.ciphertextHash: blob.sizeBytes,
    };
    var freed = 0;
    for (var start = 0; start < orphans.length; start += _proposalChunkSize) {
      final chunk = orphans
          .skip(start)
          .take(_proposalChunkSize)
          .map((blob) => blob.ciphertextHash)
          .toList(growable: false);
      final CollectionOutcome outcome;
      try {
        outcome = await _transport.collect(
          observedSeq: observedSeq,
          ciphertextHashes: chunk,
        );
      } on BlobProposalStale {
        // The account wrote something while this proposal was being built, so
        // a sibling may reference what is in it. Nothing was deleted; the
        // orphans are still orphans and the next sweep proposes them again.
        _logger.info(
          'the account moved on, so the proposal was refused whole; nothing '
          'was collected',
        );
        return freed;
      } on SessionRejected {
        rethrow;
      } on ApiException catch (error) {
        _logger.info(
          'could not propose blobs for collection (${error.message}); they '
          'stay stored',
        );
        return freed;
      }
      // `kept` is rail 4 sparing a young blob, which is an answer and not a
      // failure: it is proposed again on the next sweep.
      for (final ciphertextHash in outcome.collected) {
        freed += sizes[ciphertextHash] ?? 0;
      }
    }
    return freed;
  }

  /// Whether this device may propose anything at all — rails 1, 2 and 5.
  ///
  /// Each one is a reason the reference set just computed is narrower than the
  /// account's, and a hash missing from it would be a blob deleted while a
  /// record still needs it. Abstaining costs a day; being wrong costs an
  /// image.
  Future<bool> _mayPropose({required bool drained}) async {
    if (!drained) {
      _logger.info('the log did not drain, so nothing was proposed');
      return false;
    }
    if (await _quarantine.depth() > 0) {
      _logger.info('a version is quarantined, so nothing was proposed');
      return false;
    }
    if (await _gateway.anyDomainHoldsAVersion()) {
      _logger.info('a version is held, so nothing was proposed');
      return false;
    }
    if (await _syncRepository.pendingChangeCount() > 0) {
      // Rail 5. A queued row is a payload frozen at flush time, so a device
      // that attached a blob and detached it again holds a row naming a hash
      // its domain tables no longer name -- and collecting that hash would
      // push a reference to a blob no sibling can fetch. An outbox is empty
      // within seconds of a flush, so abstaining costs nothing.
      _logger.info('the outbox is not empty, so nothing was proposed');
      return false;
    }
    return true;
  }

  /// Writes down that the sweep ran and what it freed, and says so.
  Future<void> _record(int freedBytes) async {
    final reclaim = BlobReclaim(at: _now().toUtc(), freedBytes: freedBytes);
    await _syncRepository.saveLastBlobSweep(reclaim);
    _sweptAt = reclaim.at;
    _onSwept(reclaim);
  }
}
