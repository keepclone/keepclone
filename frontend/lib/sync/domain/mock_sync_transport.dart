import 'package:logging/logging.dart';

import 'sync_transport.dart';

/// Simulates "the server" without a real network boundary
/// (architecture.md: "the mock transport should receive outgoing changes,
/// log what would be sent to the server, simulate server communication
/// boundaries").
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
  Future<PushAck> push(List<SnapshotRecord> snapshots) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));

    final seqByClientChangeId = <String, int>{};
    int? firstSeq;
    int? lastSeq;

    for (final snapshot in snapshots) {
      _logger.info(
        'push snapshot: note=${snapshot.recordId} '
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
