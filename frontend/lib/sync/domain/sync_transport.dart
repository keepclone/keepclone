/// One queued whole-note snapshot, ready to push.
///
/// [localId] is the queue row, used only to mark the row synced afterwards.
/// [clientChangeId] is the UUID the server keys idempotency on, so a push
/// whose response was lost can be replayed verbatim.
class SnapshotRecord {
  const SnapshotRecord({
    required this.localId,
    required this.clientChangeId,
    required this.recordId,
    required this.contentJson,
  });

  final int localId;
  final String clientChangeId;
  final String recordId;
  final String contentJson;
}

/// What the server assigned, and where it put it.
///
/// [firstSeq] and [lastSeq] are null when every snapshot in the push was an
/// idempotent replay, so nothing new was stored. A caller must read that as
/// "nothing was allocated" rather than as zero.
class PushAck {
  const PushAck({
    required this.seqByClientChangeId,
    this.firstSeq,
    this.lastSeq,
  });

  final Map<String, int> seqByClientChangeId;
  final int? firstSeq;
  final int? lastSeq;
}

/// A cursor for [SyncTransport.pull], opaque to the caller: a position in
/// the account's sequence, which the client persists between runs.
class SyncCursor {
  const SyncCursor({this.value});

  final String? value;

  int get position => int.tryParse(value ?? '') ?? 0;
}

/// A snapshot the server is handing back.
///
/// [contentJson] is null exactly when [deleted] is true. Branch on
/// [deleted]: the field is omitted from the wire rather than sent as null.
class RemoteSnapshot {
  const RemoteSnapshot({
    required this.seq,
    required this.recordId,
    required this.deleted,
    this.contentJson,
  });

  final int seq;
  final String recordId;
  final String? contentJson;
  final bool deleted;
}

class PullResult {
  const PullResult({required this.snapshots, required this.nextCursor});

  final List<RemoteSnapshot> snapshots;
  final SyncCursor nextCursor;
}

/// Client-side abstraction over "the server".
///
/// Note what [pull] does *not* promise: it returns the caller's own writes
/// too. The server's log records no device, so suppressing the echo is this
/// side's job, using the sequences [push] handed back
/// (`doc/adr/0012-blind-append-only-log.md`).
abstract class SyncTransport {
  Future<PushAck> push(List<SnapshotRecord> snapshots);

  Future<PullResult> pull(SyncCursor cursor);

  /// Asks the server to drop a note and announce a tombstone.
  ///
  /// Called only once a client has observed the trash period elapse. Nothing
  /// depends on it succeeding: devices converge on the note being trashed
  /// through ordinary snapshots, and this only reclaims storage.
  Future<void> purgeRecord(String recordId);
}
