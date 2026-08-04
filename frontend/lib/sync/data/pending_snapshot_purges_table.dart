import 'package:drift/drift.dart';

/// Server-side versions this device owes the server a delete of, for records
/// that should keep only their newest one.
///
/// Labels and settings have no history requirement, so the client purges a
/// record's predecessor in the same flush that pushes a new version and their
/// steady state is one row (`doc/adr/0016-snapshot-cadence-and-retention.md`).
/// Doing that needs the predecessor's `seq`, which is knowledge only the
/// client has: it arrives in a push ack or on a pull, and is never asked for
/// again.
///
/// Holds no content, which is what separates it from `RecordSnapshots` beside
/// it: that table is the outbox of records waiting to be pushed, this one is
/// a ledger of deletes waiting to be asked for.
///
/// Rows are removed once the purge they describe has succeeded, so a purge
/// that failed while offline is simply retried on the next flush. Notes are
/// not tracked here -- every retained version of a note is one the user may
/// want back.
@DataClassName('PendingSnapshotPurgeRow')
class PendingSnapshotPurges extends Table {
  TextColumn get recordId => text()();
  IntColumn get seq => integer()();

  @override
  Set<Column> get primaryKey => {recordId, seq};
}
