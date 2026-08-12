import 'package:drift/drift.dart';

import '../domain/record_kind.dart';

/// Where each record currently is on the server, as far as this device
/// knows: one row per record, for every kind.
///
/// [clientChangeId] is the load-bearing half. A payload names the version its
/// edit started from by change id, so comparing that name against this row is
/// how a linear edit is told from a fork
/// (`doc/adr/0027-fork-detection-and-resolution.md`). [seq] is what keeps the
/// row monotone -- a record fetched by id arrives outside cursor order, and a
/// head must never move backwards.
///
/// Written from both directions, because a device learns where a record is
/// two ways: it applied a version somebody else pushed, or the server acked
/// one of its own.
///
/// **Not `PendingSnapshotPurges` beside it.** That table is a ledger of
/// deletes owed for the two kinds that keep only their newest version, with a
/// row per superseded version and nothing to say about the current one. This
/// one has a row per record, for every kind, and nothing is ever owed on it.
/// [kind] is the one thing here that is not about a version. A record the
/// account has deleted is known only by its absence from a complete re-read
/// of the log, and acting on that absence means asking the feature that owns
/// the record what it costs — which needs the kind, since a tombstone is not
/// what said so (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
@DataClassName('RecordHeadRow')
class RecordHeads extends Table {
  TextColumn get recordId => text()();
  IntColumn get seq => integer()();
  TextColumn get clientChangeId => text()();
  TextColumn get kind => textEnum<RecordKind>()();

  @override
  Set<Column> get primaryKey => {recordId};
}
