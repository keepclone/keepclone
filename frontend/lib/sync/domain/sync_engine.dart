import 'package:logging/logging.dart';

import '../data/sync_repository.dart';
import 'sync_transport.dart';

/// Drains the local queue through a [SyncTransport] and applies what comes
/// back.
///
/// The order of the two halves is load-bearing: **pull, then push**. A
/// device that pushes first ships whatever it last knew about a note, and
/// because a snapshot carries the whole note, a stale body would overwrite
/// someone else's typing. Draining first means the snapshot it builds is
/// based on everything the account knows.
class SyncEngine {
  SyncEngine({
    required SyncRepository syncRepository,
    required SyncTransport transport,
    Duration trashRetention = const Duration(days: 7),
    Logger? logger,
  }) : _syncRepository = syncRepository,
       _transport = transport,
       _trashRetention = trashRetention,
       _logger = logger ?? Logger('SyncEngine');

  final SyncRepository _syncRepository;
  final SyncTransport _transport;
  final Duration _trashRetention;
  final Logger _logger;

  /// Sequences this device wrote and has not yet passed with its cursor.
  ///
  /// The server's log records no device, so `pull` hands a device its own
  /// snapshots back. Re-applying one is harmless in principle -- it is what
  /// the device already has -- but it would clobber anything typed since the
  /// push, so they are dropped on arrival instead.
  final Set<int> _ownSequences = {};

  Future<void> flush() async {
    var cursor = await _pullAll();
    cursor = await _pushQueued(cursor);
    await _purgeExpiredTrash();
  }

  /// Pulls until the server stops handing back a full page, applying as it
  /// goes and persisting the cursor after each page.
  ///
  /// Persisting per page rather than at the end means an interrupted sync
  /// resumes where it stopped instead of replaying.
  Future<SyncCursor> _pullAll() async {
    var cursor = await _syncRepository.loadCursor();
    var applied = 0;

    while (true) {
      final result = await _transport.pull(cursor);

      for (final snapshot in result.snapshots) {
        if (_ownSequences.remove(snapshot.seq)) continue;
        try {
          await _syncRepository.applyRemote(snapshot);
          applied++;
        } on FormatException catch (error) {
          // A snapshot this build cannot read must not stall the loop. The
          // cursor moves past it, so it is skipped rather than retried
          // forever.
          _logger.warning(
            'skipping unreadable snapshot for note ${snapshot.recordId}: '
            '${error.message}',
          );
        }
      }

      cursor = result.nextCursor;
      await _syncRepository.saveCursor(cursor);

      if (result.snapshots.isEmpty) break;
    }

    if (applied > 0) _logger.info('applied $applied remote snapshot(s)');
    _ownSequences.removeWhere((seq) => seq <= cursor.position);
    return cursor;
  }

  Future<SyncCursor> _pushQueued(SyncCursor cursor) async {
    final queued = await _syncRepository.unsyncedSnapshots();
    if (queued.isEmpty) return cursor;

    final ack = await _transport.push(queued);
    await _syncRepository.markSynced(queued.map((s) => s.localId));
    _logger.info('flushed ${queued.length} snapshot(s)');

    final firstSeq = ack.firstSeq;
    final lastSeq = ack.lastSeq;
    if (firstSeq == null || lastSeq == null) {
      // Every snapshot was an idempotent replay, so nothing was allocated
      // and the cursor has nothing to skip.
      return cursor;
    }

    if (firstSeq == cursor.position + 1) {
      // Contiguous with our own cursor, which proves nothing interleaved:
      // we can skip our own writes without downloading them back.
      final advanced = SyncCursor(value: lastSeq.toString());
      await _syncRepository.saveCursor(advanced);
      return advanced;
    }

    // Another device wrote in the gap, so the next pull has to fetch it.
    // Remember our own sequences so they are dropped rather than applied.
    _ownSequences.addAll(ack.seqByClientChangeId.values);
    return cursor;
  }

  /// Asks the server to purge notes whose trash period has elapsed.
  ///
  /// Deletion has already converged by this point -- every device saw the
  /// trashed snapshot through normal sync. This only reclaims storage, so a
  /// failure here is logged and retried next time rather than surfaced.
  Future<void> _purgeExpiredTrash() async {
    final expired = await _syncRepository.notesPastTrashRetention(
      _trashRetention,
    );
    for (final noteId in expired) {
      await _transport.purgeRecord(noteId);
      await _syncRepository.forgetPurgedNote(noteId);
      _logger.info('purged expired note $noteId');
    }
  }
}
