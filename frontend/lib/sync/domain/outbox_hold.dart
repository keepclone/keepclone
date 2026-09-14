import 'record_kind.dart';

/// Why a queued row may not be sent
/// (`doc/adr/0028-outbox-gate.md`).
///
/// A fact about the row, recorded on the row: the gate either releases a row
/// or sets it aside under one of these, and there is no sixth. A row with
/// no reason is queued, which is what every push carries.
///
/// They differ in what clears them, and that is the whole reason they are
/// separate values rather than one "held" flag. Four are recomputed on
/// every gate pass and clear the moment the fact behind them does;
/// [rejectedPermanently] is the one that stays, because nothing this device
/// can do to the same bytes will make the server accept them.
///
/// [frozenByOwningDomain] is the one that is **not a fault**. Every other
/// value here is something gone wrong that a surface should report; that
/// one is the user typing.
///
/// **None is about attachments.** A note goes out as soon as it is written
/// and its bytes follow on a pass of their own, so a sibling can hold the
/// note before the picture and draws the space it reserves
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7).
///
/// **None is a full account either.** That is a state of the account, not
/// of a row: a row refused for want of room stays queued and waits for it
/// (`AccountStorage`, `doc/adr/0028-outbox-gate.md` §3).
enum OutboxHold {
  /// The row's parent is no longer the record's head, so pushing it would
  /// overwrite content this device has already seen
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). Cleared by the
  /// domain resolving the fork, which takes the row's content elsewhere.
  ///
  /// **Two sources, one fact.** This device's own head comparison finds it
  /// before a push, and the server finds it during one, when another writer
  /// moved the record between this device's pull and its push
  /// ([recordVersionMoved]). Both say the branch is based on a version the
  /// account has left behind, so both land here.
  conflict,

  /// The server refused this row and will refuse it again: the content is
  /// past a limit or malformed on the wire. Cleared only by a newer version
  /// of the same record superseding it, or by a retry that re-assembles the
  /// record from the domain tables.
  ///
  /// Not written for a full account, which refuses the same bytes only until
  /// there is room. A row an older build held under that code is released
  /// by the gate.
  rejectedPermanently,

  /// The record has a version this device could not apply, so a snapshot
  /// assembled here provably excludes content the account has
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §2). Cleared
  /// when the quarantine releases that version — by a repair, a key that
  /// arrived, or an upgrade.
  frozenByQuarantine,

  /// The record's owning domain is holding a version it could read perfectly
  /// well, so a snapshot assembled here would overwrite the version this
  /// device deliberately waited on
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  ///
  /// **Not a fault.** Today this is a note with an open editor and an
  /// unassembled edit, and what clears it is the user closing the note — no
  /// repair, no upgrade, nothing to report. A surface that treats it as one
  /// turns typing into an error state.
  frozenByOwningDomain,

  /// The record's newest version declared a `minWrite` above what this
  /// build's decoders support, so this device may show the record and not
  /// write one (`doc/adr/0026-payload-format-versioning.md`). Cleared by
  /// upgrading the app, never by anything arriving.
  needsANewerWriter,
}

/// The error type kept on a row the server refused **without naming it**,
/// having refused the whole request rather than answering per record.
///
/// A server that implements per-record atomicity answers a partial push with
/// a 200 and a list of the snapshots it would not store, and those rows keep
/// the server's own reason code. This is what is left for a server that
/// refuses the request instead: nothing points at a row, so the batch that
/// provoked the refusal is what is held (`doc/adr/0028-outbox-gate.md`).
const String refusedWholeRequest = 'refused-whole-request';

/// The server's code for a record another writer moved on while this push
/// was in flight (`doc/adr/0027-fork-detection-and-resolution.md`).
///
/// **One of the two server refusals that are not permanent.** The codes
/// that name something about the bytes that will not change hold their row
/// as [OutboxHold.rejectedPermanently]. This one names where the record now
/// is, and the next flush pulls the winning version, finds the fork against
/// it and resolves it — so the row is held as [OutboxHold.conflict] instead.
/// The other is `accountFull`, which names the account rather than the row
/// and holds nothing. Kept spelled as the server spells it: it is a wire
/// constant, matched on rather than read.
const String recordVersionMoved = 'record_version_moved';

/// What a held row may be *said* about.
///
/// A type of its own rather than the row itself, because the rule "a report
/// never contains the payload" is worth holding by construction: there is no
/// field here that could carry one, and the user is meant to copy this into
/// a bug report (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9).
///
/// The [hold] is what the sync status turns into a severity and a remedy —
/// `needsANewerWriter` means update the app, `rejectedPermanently` means
/// report it, the rest mean try again (`doc/adr/0028-outbox-gate.md` §6,
/// §7) — and what the records screen turns into a sentence and an action
/// (`RecordAttention`, `record_attention_text.dart`).
class OutboxHoldDetail {
  const OutboxHoldDetail({
    required this.recordId,
    required this.kind,
    required this.hold,
    this.errorType,
  });

  final String recordId;
  final RecordKind kind;
  final OutboxHold hold;

  /// The server's code for a refusal, whichever hold it produced —
  /// [OutboxHold.rejectedPermanently] for the refusals nothing can change,
  /// and [OutboxHold.conflict] for [recordVersionMoved]. Null for the holds
  /// this device decided on its own.
  final String? errorType;

  /// By value, because these ride on `SyncStatus` and every surface rebuilds
  /// on a status that differs. Identity would make the five-second
  /// republish rebuild the tree even when nothing moved.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OutboxHoldDetail &&
          other.recordId == recordId &&
          other.kind == kind &&
          other.hold == hold &&
          other.errorType == errorType;

  @override
  int get hashCode => Object.hash(recordId, kind, hold, errorType);

  @override
  String toString() =>
      'record $recordId (${kind.wireName}) held: ${hold.name}'
      '${errorType == null ? '' : ', $errorType'}';
}
