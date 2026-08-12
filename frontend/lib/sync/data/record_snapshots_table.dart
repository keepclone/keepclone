import 'package:drift/drift.dart';

import '../domain/outbox_hold.dart';
import '../domain/record_kind.dart';

/// The outgoing sync queue: whole records waiting to be pushed.
///
/// One queue for every kind. A note syncs as one snapshot carrying both its
/// halves (`doc/adr/0011-one-snapshot-per-note.md`), the label set syncs as
/// one record, and settings as another -- so a single queue is the only place
/// that decides when a version is worth taking.
///
/// An outbox: a row is deleted once the server has acked it, so every row
/// still here is one this device owes the server. Nothing reads a delivered
/// row -- what this device already sent is described by the domain tables,
/// not by a second copy kept here.
///
/// A row with a [holdReason] is the deliberate exception: it survives
/// precisely because it was *not* delivered, and it leaves every batch until
/// the fact that holds it goes away (`doc/adr/0028-outbox-gate.md`).
///
/// Deleting after the ack rather than before is what makes that safe: a lost
/// ack leaves the row queued, and the resend is deduplicated server-side on
/// [clientChangeId].
///
/// Not to be confused with `PendingSnapshotPurges` beside it, which holds no
/// content: this is what this device owes the server, that is what it owes
/// the server a *delete* of.
///
/// [clientChangeId] is a UUID rather than the row id. The server keys
/// idempotency on it, and a UUID needs no device qualifier -- two devices
/// numbering their local rows from 1 was the only reason the old contract had
/// to carry a device id at all.
@DataClassName('RecordSnapshotRow')
class RecordSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get clientChangeId => text()();
  TextColumn get recordId => text()();
  TextColumn get contentJson => text()();

  /// Local only, and never sent -- the server must not learn what kind of
  /// thing it is storing. Kept here so the push path can tell which records
  /// keep only their newest version without re-parsing the payload.
  TextColumn get kind => textEnum<RecordKind>()();

  /// Local only, for queue ordering. Never sent: a per-write timestamp on
  /// the server is a precise activity timeline
  /// (`doc/adr/0012-blind-append-only-log.md`). The timestamps the UI needs
  /// travel inside [contentJson].
  DateTimeColumn get createdAt => dateTime()();

  /// The change id of the version this row's edit started from, or null for
  /// a record's first version -- a root, which by definition cannot conflict
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// Mirrored here for the reason [kind] is: deciding whether a row may go
  /// out is a question about the row, and answering it should not mean
  /// re-opening a note-sized payload to read one field. The copy inside
  /// [contentJson] is the one siblings read.
  TextColumn get parentChangeId => text().nullable()();

  /// Why this row may not go out, or null while it may
  /// (`doc/adr/0028-outbox-gate.md`).
  ///
  /// The row status, encoded as the reason itself. A status column beside a
  /// reason column could disagree -- a `queued` row carrying `conflict` is a
  /// state every reader would then need a rule for -- and a held row's whole
  /// status is which fact holds it.
  TextColumn get holdReason => textEnum<OutboxHold>().nullable()();

  /// What the server called its refusal, for the row it refused.
  ///
  /// Its reason code and nothing else: a constant the report shows and a bug
  /// report can be matched on, never the payload and never a message quoting
  /// one (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9). Null
  /// for the three holds this device decided on its own, which the
  /// [holdReason] already explains.
  TextColumn get errorType => text().nullable()();
}
