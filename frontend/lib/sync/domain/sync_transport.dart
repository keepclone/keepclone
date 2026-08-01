import 'record_kind.dart';

/// One queued record version, ready to push.
///
/// [localId] is the queue row, used only to mark the row synced afterwards.
/// [clientChangeId] is the UUID the server keys idempotency on, so a push
/// whose response was lost can be replayed verbatim.
///
/// [kind] never leaves the device -- the server must not learn what it is
/// storing. It rides along because the push path has to know which records
/// keep only their newest version.
class SnapshotRecord {
  const SnapshotRecord({
    required this.localId,
    required this.clientChangeId,
    required this.recordId,
    required this.kind,
    required this.contentJson,
  });

  final int localId;
  final String clientChangeId;
  final String recordId;
  final RecordKind kind;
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

  /// Returns the newest version of each named record, bypassing the cursor.
  ///
  /// What makes bootstrap possible: a device derives its settings record id
  /// and fetches it directly, rather than decrypting the whole account before
  /// it can render anything (`doc/adr/0018-records-on-the-wire.md`). Ids the
  /// account has no record for are simply absent from the result.
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds);

  /// Asks the server to drop a note and announce a tombstone.
  ///
  /// Called only once a client has observed the trash period elapse. Nothing
  /// depends on it succeeding: devices converge on the note being trashed
  /// through ordinary snapshots, and this only reclaims storage.
  Future<void> purgeRecord(String recordId);

  /// Drops specific versions, identified by sequence alone.
  ///
  /// Used for records with no history requirement: the predecessor goes in
  /// the same flush that pushes its replacement, so their steady state is one
  /// row (`doc/adr/0016-snapshot-cadence-and-retention.md`). The server
  /// refuses to delete a record's newest version, which is the rail under
  /// this.
  Future<void> purgeSnapshots(List<int> seqs);
}
