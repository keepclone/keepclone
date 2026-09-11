import 'outbox_hold.dart';
import 'quarantined_record.dart';
import 'record_kind.dart';
import 'sync_status.dart';

/// Everything outstanding about one record, in one value.
///
/// The two lists on [SyncStatus] are keyed by direction; a user is not. A
/// record can have an edit held on the way out *and* a version held on the
/// way in, and what the user is told depends on both — a retry that only
/// re-queues a row the next gate pass holds again is worse than no button
/// at all.
///
/// Built by [recordsNeedingAttention] and [attentionFor], which are pure
/// functions of a status, so the whole table below is testable without a
/// database, a widget or a clock.
class RecordAttention {
  const RecordAttention({
    required this.recordId,
    required this.kind,
    required this.held,
    required this.quarantined,
  });

  final String recordId;

  /// What the record is, or null when nothing got far enough to say — which
  /// only happens for a version that failed at the decode boundary, before
  /// the kind inside the payload could be read
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6).
  ///
  /// Never null when [held] is not empty: an outbox row is queued by the
  /// domain that owns the kind, so it always knows.
  final RecordKind? kind;

  /// The rows the gate is holding for this record, oldest first.
  final List<OutboxHoldDetail> held;

  /// The versions this device could not apply, in the order they arrived.
  final List<QuarantineDetail> quarantined;

  /// Whether this device may not write the record.
  ///
  /// Two ways to be: a version of it is quarantined, so anything assembled
  /// here provably excludes content the account has; or the record's newest
  /// version asked for a writer this build is not
  /// (`doc/adr/0026-payload-format-versioning.md`). Never either of the two
  /// holds that are not faults — under
  /// [OutboxHold.frozenByOwningDomain] the user is the one writing the
  /// record, and under [OutboxHold.blobsNotYetStored] it is written and
  /// waiting on bytes. Both records are perfectly writable.
  bool get isFrozen =>
      quarantined.isNotEmpty || _isHeldUnder(OutboxHold.needsANewerWriter);

  /// Whether an edit of the user's is waiting to be sent.
  bool get hasWaitingEdit => held.isNotEmpty;

  /// Whether the record's own domain is holding a version of it, which is
  /// the one hold that is not a fault
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  bool get isHeldByItsDomain => _isHeldUnder(OutboxHold.frozenByOwningDomain);

  /// Whether re-assembling the record from the domain tables could get it
  /// out (`doc/adr/0028-outbox-gate.md` §5).
  ///
  /// Only the two holds a fresh assembly answers: a fork, and content the
  /// server refused. And only while nothing inbound is held — retrying a
  /// record whose version this device could not read re-queues a row the
  /// next gate pass holds again, which is a button that reports success and
  /// changes nothing.
  bool get canRetry =>
      quarantined.isEmpty &&
      (_isHeldUnder(OutboxHold.conflict) ||
          _isHeldUnder(OutboxHold.rejectedPermanently));

  /// Whether a newer version of the record is already queued behind the
  /// oldest held row.
  ///
  /// A snapshot is the whole record, so the newest row says everything the
  /// ones before it said: when it is delivered, the engine drops them
  /// (`SyncRepository.discardSuperseded`). That is ADR-0028 §5's "discard
  /// when superseded", and it is why no surface offers a discard — this is
  /// said in words instead.
  bool get isSuperseded => held.length > 1;

  bool _isHeldUnder(OutboxHold hold) => held.any((row) => row.hold == hold);
}

/// Every record with something wrong outstanding, worst-waiting first.
///
/// Reads [SyncStatus.needingAttention] rather than [SyncStatus.held], so a
/// record held only by its owning domain is absent: nothing has gone wrong
/// with it, and it is reported in the editor of the note it belongs to.
///
/// The order is the one the details already arrive in — held rows in outbox
/// order, then records that are only quarantined in `seq` order — because
/// it is predictable and needs no second sort key nobody can explain.
List<RecordAttention> recordsNeedingAttention(SyncStatus status) =>
    _byRecord(status.needingAttention, status.quarantined);

/// What is outstanding about one record, or null when nothing is.
///
/// Reads the whole of [SyncStatus.held], unlike [recordsNeedingAttention]:
/// the editor of a note is the one surface that reports the two holds
/// nothing has gone wrong about, because it is the one place either is
/// actionable — the user closes the note and the edit goes out, or the
/// upload their attachment is waiting on finishes.
RecordAttention? attentionFor(SyncStatus status, String recordId) {
  final records = _byRecord(status.held, status.quarantined);
  for (final record in records) {
    if (record.recordId == recordId) return record;
  }
  return null;
}

/// Groups both directions by record, keeping the order they arrived in.
///
/// Insertion order is the answer because Dart's maps keep it: every record
/// with a held row appears in outbox order, and the records that are only
/// quarantined follow in `seq` order.
List<RecordAttention> _byRecord(
  List<OutboxHoldDetail> held,
  List<QuarantineDetail> quarantined,
) {
  final grouped = <String, _Grouping>{};
  for (final row in held) {
    final group = grouped.putIfAbsent(row.recordId, _Grouping.new);
    group.held.add(row);
  }
  for (final version in quarantined) {
    final group = grouped.putIfAbsent(version.recordId, _Grouping.new);
    group.quarantined.add(version);
  }
  final entries = grouped.entries;
  return entries
      .map((entry) => entry.value.forRecord(entry.key))
      .toList(growable: false);
}

/// One record's two lists while they are still being filled.
class _Grouping {
  final List<OutboxHoldDetail> held = [];
  final List<QuarantineDetail> quarantined = [];

  RecordAttention forRecord(String recordId) => RecordAttention(
    recordId: recordId,
    kind: _kind,
    held: List.unmodifiable(held),
    quarantined: List.unmodifiable(quarantined),
  );

  /// What the record is, from whichever side got far enough to say. A held
  /// row always knows; a quarantined version may not, and one that does is
  /// better than nothing.
  RecordKind? get _kind {
    if (held.isNotEmpty) return held.first.kind;
    for (final version in quarantined) {
      final kind = version.kind;
      if (kind != null) return kind;
    }
    return null;
  }
}
