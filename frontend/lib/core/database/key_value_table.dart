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

/// Whether this installation forces light or dark, or follows the system.
///
/// It survives signing out, like the device id and for the same kind of
/// reason: it describes the device rather than the account. Keep's theme is
/// per-device too, and a phone forced into a desktop's theme is the wrong
/// behaviour -- which is why this is here and not in the settings record
/// (`frontend/doc/architecture/settings-and-bootstrap.md`).
const themeModeKey = 'theme_mode';

/// Whether this device has been told how long the trash keeps a note.
///
/// The banner states a rule, so it is worth reading once and not again --
/// which makes dismissing it a preference of whoever uses this installation
/// rather than a fact about the account. Writing it here is what keeps it off
/// the settings record: every write there marks that record dirty, and
/// dismissing a banner is not a change the account's other devices should
/// hear about.
///
/// **Not device-scoped**, unlike the two keys below it. What the banner
/// states is the account's window, and the next account on this device has
/// its own and has never been told it.
const trashBannerDismissedKey = 'trash_banner_dismissed';

/// The keys `AppDatabase.clearAccountData` keeps.
///
/// Everything else in every table belongs to the account that is being signed
/// out. A key added here is a claim that it describes the *installation*, and
/// that is the only claim that earns an exemption.
const deviceScopedKeys = {deviceIdKey, themeModeKey};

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
