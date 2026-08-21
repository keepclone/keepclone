import 'package:logging/logging.dart';

import 'sync_transport.dart';

/// Simulates "the server" without a real network boundary: it accepts
/// outgoing changes, logs what would have been sent, and answers as the
/// backend would.
///
/// It allocates sequences the way the backend does -- one counter, handed
/// out contiguously -- so [SyncEngine]'s cursor arithmetic is exercised
/// rather than stubbed.
class MockSyncTransport implements SyncTransport {
  MockSyncTransport({Logger? logger})
    : _logger = logger ?? Logger('MockSyncTransport');

  final Logger _logger;
  int _nextSeq = 0;

  @override
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  }) async {
    // Ignored on purpose: nothing else writes to this store, so no record
    // can have moved between a caller's read and its push.
    await Future<void>.delayed(const Duration(milliseconds: 200));

    final seqByClientChangeId = <String, int>{};
    int? firstSeq;
    int? lastSeq;

    for (final snapshot in snapshots) {
      _logger.info(
        'push snapshot: recordId=${snapshot.recordId} '
        'bytes=${snapshot.contentJson.length}',
      );
      final seq = ++_nextSeq;
      seqByClientChangeId[snapshot.clientChangeId] = seq;
      firstSeq ??= seq;
      lastSeq = seq;
    }

    _logger.info('push complete: ${snapshots.length} snapshot(s)');

    return PushAck(
      seqByClientChangeId: seqByClientChangeId,
      firstSeq: firstSeq,
      lastSeq: lastSeq,
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return PullResult(
      snapshots: const [],
      nextCursor: SyncCursor(value: _nextSeq.toString()),
    );
  }

  /// Nothing here seals anything, so an envelope is its own payload.
  @override
  Future<RemoteContent> reopen(
    String envelope, {
    required String recordId,
  }) async => ReadableContent(envelope: envelope, payloadJson: envelope);

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async {
    // Nothing was ever stored here, so no id resolves to a record. That is
    // the same answer a real server gives a brand-new account.
    return const [];
  }

  @override
  Future<void> purgeRecord(String recordId) async {
    _logger.info('purge record $recordId');
  }

  @override
  Future<void> purgeSnapshots(List<int> seqs) async {
    _logger.info('purge ${seqs.length} superseded version(s)');
  }
}
