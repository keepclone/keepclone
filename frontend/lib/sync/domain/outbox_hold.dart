import 'record_kind.dart';

/// Why a queued row may not be sent
/// (`doc/adr/0028-outbox-gate.md`).
///
/// A fact about the row, recorded on the row: the gate either releases a row
/// or sets it aside under one of these, and there is no fifth. A row with no
/// reason is queued, which is what every push carries.
///
/// They differ in what clears them, and that is the whole reason they are
/// separate values rather than one "held" flag. Three are recomputed on
/// every gate pass and clear the moment the fact behind them does;
/// [rejectedPermanently] is the one that stays, because nothing this device
/// can do to the same bytes will make the server accept them.
enum OutboxHold {
  /// The row's parent is no longer the record's head, so pushing it would
  /// overwrite content this device has already seen
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). Cleared by the
  /// domain resolving the fork, which takes the row's content elsewhere.
  conflict,

  /// The server refused this row and will refuse it again: the content is
  /// past a limit or malformed on the wire. Cleared only by a newer version
  /// of the same record superseding it, or by a retry that re-assembles the
  /// record from the domain tables.
  rejectedPermanently,

  /// The record has a version this device could not apply, or one a domain
  /// is deliberately holding, so a snapshot assembled here provably excludes
  /// content the account has
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §2,
  /// `doc/adr/0030-versions-arriving-under-a-live-editor.md`). Cleared when
  /// that hold clears.
  frozenByInboundHold,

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
/// §7). Naming the record itself, and acting on it, is `F046`'s.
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

  /// The server's code for a refusal, for [OutboxHold.rejectedPermanently].
  /// Null for the holds this device decided on its own.
  final String? errorType;

  @override
  String toString() =>
      'record $recordId (${kind.wireName}) held: ${hold.name}'
      '${errorType == null ? '' : ', $errorType'}';
}
