//! A device coming back to an account whose records it still holds.

use keepclone_storage::Storage;

use crate::SyncError;
use crate::status::AccountState;
use crate::store;

/// Puts this device back on the account these tables already hold: the
/// pull position goes to the start of the log, and a signed-out state —
/// recorded when the server refused the token this device used to have —
/// is forgotten.
///
/// **Nothing stored is touched.** The records stay, the outbox stays, and
/// what this device edited while it was away is still owed. Reading the
/// log again from zero is what closes the gap, because the engine merges
/// a row it has already applied into the same state (ADR-0040) — so
/// there is no reconciler here and no list of what to compare.
///
/// It runs without an engine, before the account is opened, which is why
/// it takes the database rather than a `SyncEngine`.
pub fn rejoin(storage: &mut Storage) -> Result<(), SyncError> {
    storage.transaction(|db| {
        let mut cursor = store::cursor(db)?;
        cursor.cursor = 0;
        cursor.last_pull_at = None;
        if cursor.account_state == AccountState::SignedOut {
            cursor.account_state = AccountState::Ok;
            cursor.state_app_version = None;
        }
        store::save_cursor(db, &cursor)
    })
}
