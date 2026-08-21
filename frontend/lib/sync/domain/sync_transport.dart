import 'outbox_hold.dart';
import 'record_kind.dart';

/// One record version in the outbox.
///
/// [localId] is the outbox row, used only to delete it once the server has
/// acked it. [clientChangeId] is the UUID the server keys idempotency on, so
/// a push whose response was lost can be replayed verbatim.
///
/// [kind] never leaves the device -- the server must not learn what it is
/// storing. It rides along because the push path has to know which records
/// keep only their newest version.
///
/// [parentChangeId] names the version this one's edit started from, and is
/// null for a record's first version. It is what the gate checks a row
/// against before releasing it
/// (`doc/adr/0027-fork-detection-and-resolution.md`); the payload carries
/// the same value for siblings to read.
///
/// [hold] is null for a row that may go out and names the fact holding it
/// back otherwise (`doc/adr/0028-outbox-gate.md`). Every snapshot handed to
/// [SyncTransport.push] has none: the gate is what decides, and the
/// transport only carries.
class QueuedSnapshot {
  const QueuedSnapshot({
    required this.localId,
    required this.clientChangeId,
    required this.recordId,
    required this.kind,
    required this.contentJson,
    this.parentChangeId,
    this.hold,
    this.errorType,
  });

  final int localId;
  final String clientChangeId;
  final String recordId;
  final RecordKind kind;
  final String contentJson;
  final String? parentChangeId;
  final OutboxHold? hold;

  /// What the server called its refusal, for a row it refused. Null for
  /// every other row, held or not.
  final String? errorType;
}

/// One snapshot the server refused, and why.
///
/// [field] names the part of the snapshot that failed, and is null for a
/// snapshot that was fine on its own and went down with its record's group
/// -- a push is atomic per record, so a version chain is never half stored
/// (`doc/adr/0028-outbox-gate.md`). [reason] is the server's code for the
/// refusal, kept on the held row as its error type.
class RejectedSnapshot {
  const RejectedSnapshot({
    required this.clientChangeId,
    required this.reason,
    this.field,
  });

  final String clientChangeId;
  final String reason;
  final String? field;
}

/// What the server assigned, where it put it, and what it refused.
///
/// [firstSeq] and [lastSeq] are null when every snapshot in the push was an
/// idempotent replay, so nothing new was stored. A caller must read that as
/// "nothing was allocated" rather than as zero.
///
/// [seqByClientChangeId] describes the stored snapshots only, so a row
/// missing from it was **not** delivered: the caller deletes what was
/// acknowledged and holds what [rejected] names, rather than reading a 200
/// as "the whole batch landed".
class PushAck {
  const PushAck({
    required this.seqByClientChangeId,
    this.firstSeq,
    this.lastSeq,
    this.rejected = const [],
  });

  final Map<String, int> seqByClientChangeId;
  final int? firstSeq;
  final int? lastSeq;
  final List<RejectedSnapshot> rejected;
}

/// A cursor for [SyncTransport.pull], opaque to the caller: a position in
/// the account's sequence, which the client persists between runs.
class SyncCursor {
  const SyncCursor({this.value});

  final String? value;

  int get position => int.tryParse(value ?? '') ?? 0;
}

/// What a snapshot carries, once the codec has had a go at its envelope.
///
/// A sealed type rather than a nullable payload, because the third state is
/// the one that used to be silently dropped: an envelope this device cannot
/// open is a fact to carry inland and hold, not an absence
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
sealed class RemoteContent {
  const RemoteContent({required this.envelope});

  /// The payload exactly as it came off the wire, still sealed.
  ///
  /// Kept even when it opened: a record that decodes and then cannot be
  /// applied is held as it arrived, so the retry after an upgrade reads
  /// what the writer wrote rather than what this build could make of it
  /// (`doc/adr/0026-payload-format-versioning.md`).
  final String envelope;
}

/// The envelope opened, and this is what was inside.
final class ReadableContent extends RemoteContent {
  const ReadableContent({required super.envelope, required this.payloadJson});

  final String payloadJson;
}

/// The envelope did not open on this device, for the reason named by
/// [errorType] -- one of the constants in `unreadable_record.dart`.
final class UnreadableContent extends RemoteContent {
  const UnreadableContent({required super.envelope, required this.errorType});

  final String errorType;
}

/// A snapshot the server is handing back.
///
/// [content] is null exactly when [deleted] is true. Branch on [deleted]:
/// the field is omitted from the wire rather than sent as null.
///
/// [clientChangeId] names this version. A payload names the version its edit
/// started from by the same id, which is what lets a device tell a fork from
/// a linear edit (`doc/adr/0027-fork-detection-and-resolution.md`).
class RemoteSnapshot {
  const RemoteSnapshot({
    required this.seq,
    required this.recordId,
    required this.deleted,
    required this.clientChangeId,
    this.content,
  });

  final int seq;
  final String recordId;
  final RemoteContent? content;
  final bool deleted;
  final String clientChangeId;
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
  /// Sends a batch, saying per record which version it supersedes.
  ///
  /// [expectedSeqByRecordId] carries one key per record in [snapshots]: the
  /// `seq` this device believes is that record's newest, and `0` for a
  /// record it believes the account has no version of yet. The server
  /// refuses a record another writer has moved past the named version, which
  /// is what closes the gap between the pull that read the head and this
  /// push (`doc/adr/0027-fork-detection-and-resolution.md`).
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  });

  Future<PullResult> pull(SyncCursor cursor);

  /// Opens an envelope this device already holds, without asking the server
  /// for anything.
  ///
  /// The retry path for a held record: the quarantine keeps envelopes, and
  /// the codec that could not open one the first time lives here
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`). Having the
  /// caller come back through the transport is what keeps a decrypting
  /// codec out of `SyncEngine` and the domains, which is the placement
  /// `doc/encryption.md` describes.
  Future<RemoteContent> reopen(String envelope, {required String recordId});

  /// Returns the newest version of each named record, bypassing the cursor.
  /// Ids the account has no record for are simply absent from the result.
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds);

  /// Asks the server to drop a note and announce a tombstone.
  ///
  /// Called only once a client has observed the trash period elapse. Nothing
  /// depends on it succeeding: devices converge on the record being trashed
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
