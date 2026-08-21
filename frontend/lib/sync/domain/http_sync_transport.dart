import 'package:logging/logging.dart';

import '../data/dto/sync_dtos.dart';
import '../data/sync_api_client.dart';
import 'sync_codec.dart';
import 'sync_transport.dart';
import 'unreadable_record.dart';

/// The real [SyncTransport]: talks to the keepclone backend over HTTP.
///
/// Content is wrapped by a [SyncCodec] on the way out and unwrapped on the
/// way in, so the server only ever stores envelopes.
class HttpSyncTransport implements SyncTransport {
  HttpSyncTransport({
    required SyncApiClient apiClient,
    required SyncCodec codec,
    Logger? logger,
  }) : _apiClient = apiClient,
       _codec = codec,
       _logger = logger ?? Logger('HttpSyncTransport');

  final SyncApiClient _apiClient;
  final SyncCodec _codec;
  final Logger _logger;

  @override
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  }) async {
    final outgoing = <SnapshotDto>[];
    for (final snapshot in snapshots) {
      outgoing.add(
        SnapshotDto(
          clientChangeId: snapshot.clientChangeId,
          recordId: snapshot.recordId,
          contentJson: await _codec.encode(
            snapshot.contentJson,
            recordId: snapshot.recordId,
          ),
        ),
      );
    }

    final response = await _apiClient.push(
      PushRequestDto(
        snapshots: outgoing,
        expectedSeqByRecordId: expectedSeqByRecordId,
      ),
    );

    _logger.info('pushed ${snapshots.length} snapshot(s)');
    if (response.rejected.isNotEmpty) {
      _logger.warning(
        'the server refused ${response.rejected.length} snapshot(s)',
      );
    }

    return PushAck(
      seqByClientChangeId: response.seqByClientChangeId,
      firstSeq: response.firstSeq,
      lastSeq: response.lastSeq,
      rejected: response.rejected
          .map(
            (rejected) => RejectedSnapshot(
              clientChangeId: rejected.clientChangeId,
              reason: rejected.reason,
              field: rejected.field,
            ),
          )
          .toList(growable: false),
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    final response = await _apiClient.pull(
      PullRequestDto(cursor: SyncCursorDto(value: cursor.value)),
    );

    final snapshots = await _received(response.snapshots);
    if (snapshots.isNotEmpty) {
      _logger.info('pulled ${snapshots.length} snapshot(s)');
    }

    return PullResult(
      snapshots: snapshots,
      nextCursor: SyncCursor(value: response.nextCursor.value),
    );
  }

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async {
    if (recordIds.isEmpty) return const [];
    final response = await _apiClient.fetchRecords(
      FetchRecordsRequestDto(recordIds: recordIds),
    );
    _logger.info('fetched ${response.snapshots.length} record(s) by id');
    return await _received(response.snapshots);
  }

  @override
  Future<RemoteContent> reopen(String envelope, {required String recordId}) =>
      _open(envelope, recordId: recordId);

  @override
  Future<void> purgeRecord(String recordId) async {
    await _apiClient.purgeRecord(recordId);
    _logger.info('purged record $recordId');
  }

  @override
  Future<void> purgeSnapshots(List<int> seqs) async {
    if (seqs.isEmpty) return;
    await _apiClient.purgeSnapshots(PurgeSnapshotsRequestDto(seqs: seqs));
    _logger.info('purged ${seqs.length} superseded version(s)');
  }

  /// Unwraps envelopes, handing on the ones this build cannot open rather
  /// than dropping them.
  ///
  /// Dropping is what this used to do, and the cursor is forward-only, so a
  /// device that was merely locked lost the record for good
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`). Whether an
  /// unopened envelope is held, and for how long, is decided inland; all
  /// that is decided here is that it survives the boundary.
  Future<List<RemoteSnapshot>> _received(
    List<RemoteSnapshotDto> incoming,
  ) async {
    final snapshots = <RemoteSnapshot>[];
    for (final snapshot in incoming) {
      if (snapshot.deleted) {
        // A tombstone carries no payload, so there is nothing to decode and
        // nothing an older build could fail to read.
        snapshots.add(
          RemoteSnapshot(
            seq: snapshot.seq,
            recordId: snapshot.recordId,
            deleted: true,
            clientChangeId: snapshot.clientChangeId,
          ),
        );
        continue;
      }

      snapshots.add(
        RemoteSnapshot(
          seq: snapshot.seq,
          recordId: snapshot.recordId,
          deleted: false,
          clientChangeId: snapshot.clientChangeId,
          content: await _open(
            snapshot.contentJson ?? '',
            recordId: snapshot.recordId,
          ),
        ),
      );
    }
    return snapshots;
  }

  /// One envelope, opened or reported as unopenable.
  ///
  /// The failure is logged without the codec's message: what it says is
  /// mostly the scheme it met, but this is the one boundary where a
  /// well-meaning `${error}` would put ciphertext or plaintext into a log
  /// destined for a bug report
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9).
  Future<RemoteContent> _open(
    String envelope, {
    required String recordId,
  }) async {
    try {
      final payloadJson = await _codec.decode(envelope, recordId: recordId);
      return ReadableContent(envelope: envelope, payloadJson: payloadJson);
    } on SyncCodecException {
      _logger.warning('could not open the payload for record $recordId');
      return UnreadableContent(
        envelope: envelope,
        errorType: undecryptableEnvelope,
      );
    }
  }
}
