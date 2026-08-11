import 'package:logging/logging.dart';

import '../data/dto/sync_dtos.dart';
import '../data/sync_api_client.dart';
import 'sync_codec.dart';
import 'sync_transport.dart';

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
  Future<PushAck> push(List<QueuedSnapshot> snapshots) async {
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

    final response = await _apiClient.push(PushRequestDto(snapshots: outgoing));

    _logger.info('pushed ${snapshots.length} snapshot(s)');

    return PushAck(
      seqByClientChangeId: response.seqByClientChangeId,
      firstSeq: response.firstSeq,
      lastSeq: response.lastSeq,
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    final response = await _apiClient.pull(
      PullRequestDto(cursor: SyncCursorDto(value: cursor.value)),
    );

    final snapshots = await _readable(response.snapshots);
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
    return await _readable(response.snapshots);
  }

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

  /// Unwraps envelopes, dropping the ones this build cannot read.
  Future<List<RemoteSnapshot>> _readable(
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

      try {
        snapshots.add(
          RemoteSnapshot(
            seq: snapshot.seq,
            recordId: snapshot.recordId,
            deleted: false,
            clientChangeId: snapshot.clientChangeId,
            contentJson: await _codec.decode(
              snapshot.contentJson ?? '',
              recordId: snapshot.recordId,
            ),
          ),
        );
      } on SyncCodecException catch (error) {
        // One unreadable payload (e.g. written by a device with encryption
        // enabled) must not stall the whole sync loop. The cursor still
        // advances past it, so this is skipped rather than retried forever.
        _logger.warning(
          'skipping unreadable payload for record ${snapshot.recordId}: '
          '${error.message}',
        );
      }
    }
    return snapshots;
  }
}
