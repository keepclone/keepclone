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
    SyncCodec codec = const PlaintextSyncCodec(),
    Logger? logger,
  }) : _apiClient = apiClient,
       _codec = codec,
       _logger = logger ?? Logger('HttpSyncTransport');

  final SyncApiClient _apiClient;
  final SyncCodec _codec;
  final Logger _logger;

  @override
  Future<PushAck> push(List<SnapshotRecord> snapshots) async {
    final response = await _apiClient.push(
      PushRequestDto(
        snapshots: [
          for (final snapshot in snapshots)
            SnapshotDto(
              clientChangeId: snapshot.clientChangeId,
              noteId: snapshot.noteId,
              contentJson: _codec.encode(snapshot.contentJson),
            ),
        ],
      ),
    );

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

    final snapshots = <RemoteSnapshot>[];
    for (final snapshot in response.snapshots) {
      if (snapshot.deleted) {
        // A tombstone carries no payload, so there is nothing to decode and
        // nothing an older build could fail to read.
        snapshots.add(
          RemoteSnapshot(
            seq: snapshot.seq,
            noteId: snapshot.noteId,
            deleted: true,
          ),
        );
        continue;
      }

      try {
        snapshots.add(
          RemoteSnapshot(
            seq: snapshot.seq,
            noteId: snapshot.noteId,
            deleted: false,
            contentJson: _codec.decode(snapshot.contentJson ?? ''),
          ),
        );
      } on SyncCodecException catch (error) {
        // One unreadable payload (e.g. written by a device with encryption
        // enabled) must not stall the whole sync loop. The cursor still
        // advances past it, so this is skipped rather than retried forever.
        _logger.warning(
          'skipping unreadable snapshot for note ${snapshot.noteId}: '
          '${error.message}',
        );
      }
    }

    if (snapshots.isNotEmpty) {
      _logger.info('pulled ${snapshots.length} snapshot(s)');
    }

    return PullResult(
      snapshots: snapshots,
      nextCursor: SyncCursor(value: response.nextCursor.value),
    );
  }

  @override
  Future<void> purgeNote(String noteId) async {
    await _apiClient.purgeNote(noteId);
    _logger.info('purged note $noteId');
  }
}
