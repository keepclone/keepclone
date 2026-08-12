import 'package:drift/drift.dart';

/// Generic local key/value storage for the few facts that are not records.
@DataClassName('KeyValueRow')
class KeyValueEntries extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// This installation's stable identity, generated once and reused forever.
///
/// It survives signing out: it identifies the device, not the account, so
/// re-enrolling updates the same server row instead of leaving a dead one
/// behind.
const deviceIdKey = 'device_id';

/// Which account the data in this database belongs to.
///
/// It lives beside the data rather than with the session credential so that
/// wiping the database clears the binding in the same transaction. That is
/// what makes "signing in as someone else must not expose the previous
/// account's notes" hold even when sign-out never ran -- after a crash, a
/// reinstall over old data, or a restored backup.
const accountIdKey = 'account_id';

/// How far this device has pulled the account's log.
///
/// `SyncRepository` owns it, and it is named here beside the other keys
/// because enrolment drops it: a device rejoining an account it was signed
/// out of has to re-read the log from the start.
const syncCursorKey = 'sync_cursor';

/// When this device last finished a sync, as an ISO-8601 UTC string.
///
/// Durable rather than per-process because the defect it describes is "this
/// has been broken for a week": a timestamp that reset at every launch could
/// only ever say "not since this app opened", which is the state a healthy
/// device is in for its first five seconds. `SyncStatusTracker` owns it, and
/// it lives beside the cursor because it is the same kind of fact — where
/// this device got to with the account.
const lastSuccessfulSyncKey = 'last_successful_sync';

/// That this device rejoined its account still owing it work, so the next
/// sync has a reconciliation to run
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
///
/// Written by enrolment and cleared by sync, which is why it is here rather
/// than in either feature's own file. The value is the account it was written
/// for: wiping the database on an account switch takes it, and the account id
/// beside it is what makes that check possible rather than merely likely.
const rejoinReconciliationKey = 'rejoin_reconciliation';
