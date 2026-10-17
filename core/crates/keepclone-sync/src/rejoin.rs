//! A device coming back to an account whose records it still holds.

use keepclone_storage::Storage;

use crate::SyncError;
use crate::status::AccountState;
use crate::store;

/// Puts this device back on the account these tables already hold: the
/// pull position goes to the start of the log, a signed-out state —
/// recorded when the server refused the token this device used to have —
/// is forgotten, and every note the account had is marked as awaiting
/// the log read again. One transaction, so a rejoin is all of that or
/// none of it.
///
/// **"Had" includes "may have had".** A note made here whose push went
/// out and was never answered — the answer lost, the process ended
/// first — may be stored there, and once the account has deleted it and
/// collected the tombstone the server cannot tell a replay of that push
/// from a first one. So it is marked as a stored note is
/// (`store::await_reread`): if the re-read never names it, it ends as
/// one, its owed row kept as a copy with the notice rather than stored
/// again under the deleted id. A push that never connected, or was
/// answered, adds no such doubt; only an ack takes away the doubt an
/// earlier unanswered push left.
///
/// **The records stay, the outbox stays**, and what this device edited
/// while it was away is still owed. Reading the log again from zero
/// closes most of the gap, because the engine merges a row it has
/// already applied into the same state (ADR-0040). What it cannot close
/// is a note the account deleted for good while this device was away:
/// the tombstone that said so may have been collected, since a
/// signed-out device holds no cursor that keeps it, and then no row of
/// the re-read names the note at all (ADR-0013).
///
/// So the verdict is by absence, and it is the pull's. Each page clears
/// the mark of every record it names; the pull that drains the log ends
/// each note still marked as a tombstone would, keeping an edit this
/// device owes of it as a note of its own; and nothing is pushed while a
/// note is marked, so an owed edit never reaches the server under an id
/// the account deleted (`pass.rs`, `push.rs`). The marks are rows, so a
/// re-read cut off part-way resumes from the saved cursor like any pull.
///
/// **The log's identity and Seen stay** (`restart.rs`): they say what this
/// device heard from the server, which a new token does not change. A
/// device signed out because the server was restored from an older backup
/// — its token is not in the backup — names on its first pull a position
/// the restored log does not reach, and puts its notes back rather than
/// judging them by an absence the restore made.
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
        store::save_cursor(db, &cursor)?;
        store::await_reread(db)
    })
}
