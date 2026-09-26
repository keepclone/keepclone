//! The transfer of a note's pictures, beside the record flush and never
//! inside it (ADR-0014 §7): the free, then the uploads, then the
//! downloads.
//!
//! ```text
//! free      every row the account has answered for and no note names
//!           any more loses its row and its bytes
//! upload    what a note names and the account has not stored yet,
//!           oldest first; nothing while the account is full
//! download  what the notes name and this device holds no bytes for,
//!           once this session's pull has reached the end of the log:
//!           what a drawing is waiting on first, the most recently
//!           updated note's next
//! ```
//!
//! The deletes are not here. They are an act, and they go out in
//! `sync_pass` before the pull and the push (§5), because on a full
//! account the room a delete frees has to be free before the edit's
//! version asks for it.

use std::collections::BTreeSet;
use std::ops::ControlFlow;

use keepclone_crypto::blob_envelope::{address as address_of, is_address};

use crate::SyncError;
use crate::blobs::{self, BlobState, NotesNaming};
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::BlobExchange;
use crate::note_index::{self, Walker};
use crate::pass::Step;
use crate::ports::{Clock, Http, Method};
use crate::status::{AccountState, PassOutcome};
use crate::store;
use crate::wire::blob_path;

/// How long a device waits before asking again for an address the
/// account holds nothing at yet (ADR-0014 §6).
pub const FIRST_WAIT_MILLIS: i64 = 2_000;

/// The longest that wait grows to. A few minutes: the bytes are on
/// another device's uplink, and nothing here can hurry it.
pub const LONGEST_WAIT_MILLIS: i64 = 4 * 60_000;

/// How long a device waits before asking again for an address whose
/// body stalled after the server answered.
///
/// A stall costs the pass the picture's whole bound (2 minutes,
/// `RequestBounds::picture`) before it gives up, and the next transfer
/// is due 5 s after the last one started, so it is due at once. A wait
/// shorter than the stall has the core held by that picture most of the
/// time. Twice the picture bound caps the share at a third on the first
/// repeat, and doubling the wait with each stall shrinks it after.
pub const FIRST_STALL_WAIT_MILLIS: i64 = LONGEST_WAIT_MILLIS;

/// The longest the wait after a stall grows to: an hour, when a
/// stalling picture holds the core about 3% of the time.
pub const LONGEST_STALL_WAIT_MILLIS: i64 = 60 * 60_000;

/// How long one transfer pass spends on blob calls before it ends and
/// leaves the rest owed to the next one.
///
/// Short, because the pass holds the core and every command waits
/// behind it: a command waits at most this and one request. Time on the
/// engine's clock from the pass's start, checked after each call, so
/// every pass makes at least one whatever it costs. Chosen, not
/// measured.
pub const TRANSFER_BUDGET_MILLIS: i64 = 2_000;

/// An address a drawing is waiting on: when to ask again, and the wait
/// that earned.
///
/// In memory on the engine, because it must not outlive the process — a
/// device just started asks at once rather than serving a wait it wrote
/// down yesterday.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Wait {
    pub(crate) ask_again_at: i64,
    pub(crate) waited_millis: i64,
}

/// What one transfer pass moved, by address, and the state that stopped
/// it. Addresses rather than counts, because what a caller redraws is
/// one picture's state, and a count beside a list could disagree with it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransferOutcome {
    /// The account stored these, in the order they went.
    pub uploaded: Vec<String>,
    /// The account refused these as past its per-blob ceiling (a 413).
    pub refused: Vec<String>,
    /// The account refused these with a status no blob answer reads —
    /// the backend's 400 for a hash that does not match, a proxy's 403.
    /// Still owed, and sent again, and refused again, on every pass.
    pub rejected: Vec<String>,
    /// The pass landed these on this device, in the order they came.
    pub downloaded: Vec<String>,
    /// Rows the free let go of: bytes this device kept for a picture no
    /// note names any more.
    pub freed: usize,
    pub ended: PassOutcome,
}

/// What a download came back with.
pub enum Downloaded {
    /// The bytes, still sealed, and stored here.
    Bytes(Vec<u8>),
    /// The account holds nothing at the address yet: asked again later,
    /// never "gone" (ADR-0014 §6).
    NotYetStored,
    /// A device removed the picture.
    Deleted,
    /// The bytes do not hash to the address they were asked for. They
    /// are kept nowhere, and this process asks for the address no more.
    AddressMismatch { actual: String },
    /// Unreachable, a 5xx, a 426 or a 401.
    Ended(PassOutcome),
}

/// What the transfer pass that ran last moved, by address, each entry
/// written as its row committed.
///
/// **Kept on the engine, not only returned**, because a pass that ends
/// in an error has already committed what it moved: an upload the
/// account confirmed, a 413 marked, bytes stored. A caller that redraws
/// only on success would leave those pictures drawn as they were.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TransferMoved {
    /// The account stored these, in the order they went.
    pub uploaded: Vec<String>,
    /// The account refused these as past its per-blob ceiling (a 413).
    pub refused: Vec<String>,
    /// The account refused these with a status no blob answer reads.
    pub rejected: Vec<String>,
    /// The pass landed these on this device, in the order they came.
    pub downloaded: Vec<String>,
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// One transfer pass. A caller runs it beside [`SyncEngine::sync_pass`];
    /// when it is due is the shell's to decide.
    ///
    /// What it moved is also [`SyncEngine::last_transfer_moved`], on
    /// either answer: an error ends the pass, and takes back nothing it
    /// committed before it.
    pub async fn transfer_pass(
        &mut self,
    ) -> Result<TransferOutcome, SyncError> {
        self.transfer_moved = TransferMoved::default();
        let (freed, ended) = self.transfer_steps().await?;
        let moved = self.transfer_moved.clone();
        Ok(TransferOutcome {
            uploaded: moved.uploaded,
            refused: moved.refused,
            rejected: moved.rejected,
            downloaded: moved.downloaded,
            freed,
            ended,
        })
    }

    /// What the transfer pass that ran last moved. Cleared as a pass
    /// starts, so one that ended before asking the server anything
    /// answers nothing.
    pub fn last_transfer_moved(&self) -> TransferMoved {
        self.transfer_moved.clone()
    }

    /// The free, the uploads and the downloads: how many rows the free
    /// let go of, and what stopped the pass.
    ///
    /// **The notes are read once**, by the free inside its own
    /// transaction; the uploads and the download order answer from that
    /// walk. Nothing between them writes a note, and a walk reads every
    /// closed note from the device's index and the open one from the
    /// kept copy.
    async fn transfer_steps(
        &mut self,
    ) -> Result<(usize, PassOutcome), SyncError> {
        if let Some(stopped) = self.stopped()? {
            return Ok((0, stopped));
        }
        let started = self.clock.now_millis();
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        let freed =
            note_index::walked(&mut self.storage, walker, blobs::free_unnamed)?;
        let named = freed.notes.named();
        if let Some(ended) = self.upload_owed(&named, started).await? {
            return Ok((freed.count, ended));
        }
        let ended = self.download_missing(&freed.notes, started).await?;
        Ok((freed.count, ended.unwrap_or(PassOutcome::Completed)))
    }

    /// Whether the pass that started at `started` has spent
    /// [`TRANSFER_BUDGET_MILLIS`]. A pass ended by it is `Completed`:
    /// nothing failed, and what is still owed is read from the rows.
    fn spent_budget(&self, started: i64) -> bool {
        self.clock.now_millis() - started >= TRANSFER_BUDGET_MILLIS
    }

    /// The deletes this device owes, first in `sync_pass` (ADR-0014 §5).
    ///
    /// The account answers 204 for a stored blob, a deleted one and an
    /// address it never held alike, so anything that is not a reason to
    /// end the pass settles the debt: a delete kept forever would be
    /// sent on every pass for the life of the device.
    pub(crate) async fn send_blob_deletes(
        &mut self,
    ) -> Result<Step, SyncError> {
        for address in self.storage.transaction(blobs::owed_deletes)? {
            let path = blob_path(&address)?;
            let answer = self
                .blob_exchange(Method::Delete, &path, Vec::new())
                .await?;
            match answer {
                BlobExchange::Ended(ended) => {
                    return Ok(ControlFlow::Break(ended));
                }
                // The 204 came and its empty body did not: whether the
                // account took the delete is unknown, so it stays owed.
                BlobExchange::BodyLost => {
                    return Ok(ControlFlow::Break(PassOutcome::Unreachable));
                }
                _ => {}
            }
            self.storage
                .transaction(|db| blobs::settle_delete(db, &address))?;
        }
        Ok(ControlFlow::Continue(()))
    }

    /// A drawing is waiting on this address: one download now, and the
    /// address is remembered, so a pass asks again if this call is told
    /// "not yet".
    ///
    /// A string that is not a content address is
    /// [`SyncError::NotABlobAddress`] before anything is remembered or
    /// asked for: no blob lives at one, and a pass that kept asking for
    /// it would ask forever.
    pub async fn download_blob(
        &mut self,
        address: &str,
    ) -> Result<Downloaded, SyncError> {
        if !is_address(address) {
            return Err(SyncError::NotABlobAddress {
                address: address.to_owned(),
            });
        }
        // A drawing asks again whenever it is drawn; a stalled address
        // asked for on each would hold the core a picture bound each
        // time. The answer is the one the stall gave.
        if self.stall_put_off(address) {
            return Ok(Downloaded::Ended(PassOutcome::Unreachable));
        }
        let now = self.clock.now_millis();
        self.wanted_blobs.entry(address.to_owned()).or_insert(Wait {
            ask_again_at: now,
            waited_millis: 0,
        });
        self.fetch_blob(address).await
    }

    /// The user asked for a sync: every picture the account refused as
    /// too large is owed again, and every wait is over.
    ///
    /// The addresses whose bytes did not hash stay refused: those are
    /// this build's own fault and asking again would only spend the
    /// uplink twice.
    pub fn retry_refused_blobs(&mut self) -> Result<(), SyncError> {
        for wait in self.wanted_blobs.values_mut() {
            wait.ask_again_at = i64::MIN;
            wait.waited_millis = 0;
        }
        // Over, but remembered: a picture that stalls again is put off
        // for longer than last time.
        for wait in self.stalled_blobs.values_mut() {
            wait.ask_again_at = i64::MIN;
        }
        self.storage.transaction(blobs::clear_too_large_marks)
    }

    /// Every blob a note names that the account has not answered for,
    /// oldest first.
    ///
    /// A pending blob no record names is not sent: an address on no note
    /// is bytes the account would hold for nobody. It stays pending all
    /// the same — the bytes are the only copy there is.
    ///
    /// Ends `Completed` once the pass's budget is spent, with the rest
    /// still pending and the downloads left for a later pass.
    async fn upload_owed(
        &mut self,
        named: &BTreeSet<String>,
        started: i64,
    ) -> Result<Option<PassOutcome>, SyncError> {
        if self.account_state()? == AccountState::Full {
            return Ok(None);
        }
        for row in self.storage.transaction(blobs::pending)? {
            if !named.contains(&row.address) {
                continue;
            }
            let address = row.address;
            let held = self
                .storage
                .transaction(|db| blobs::bytes_of(db, &address))?;
            let Some(bytes) = held else { continue };
            if let Some(ended) = self.upload(&address, bytes).await? {
                return Ok(Some(ended));
            }
            if self.spent_budget(started) {
                return Ok(Some(PassOutcome::Completed));
            }
            if self.account_state()? == AccountState::Full {
                break;
            }
        }
        Ok(None)
    }

    /// One `PUT`, and what its answer does to the row.
    async fn upload(
        &mut self,
        address: &str,
        bytes: Vec<u8>,
    ) -> Result<Option<PassOutcome>, SyncError> {
        let now = self.clock.now_millis();
        let path = blob_path(address)?;
        match self.blob_exchange(Method::Put, &path, bytes).await? {
            // 200 and 201 alike: the account holds these bytes, whether
            // or not this call is what put them there.
            BlobExchange::Answered(_) => {
                self.storage.transaction(|db| blobs::confirm(db, address))?;
                self.transfer_moved.uploaded.push(address.to_owned());
            }
            BlobExchange::Ended(ended) => return Ok(Some(ended)),
            // The status came and the rest did not: whether the account
            // stored the bytes is unknown, so the row stays pending and
            // the next pass sends them again, answered 200 if it did.
            BlobExchange::BodyLost => {
                return Ok(Some(PassOutcome::Unreachable));
            }
            // The row stays pending and the account becomes full: the
            // same bytes are taken the moment there is room.
            BlobExchange::AccountFull => self.record_account_full().await?,
            // Marked, not dropped: no pass sends it again on its own,
            // and a sync the user asks for clears the mark.
            BlobExchange::TooLarge => {
                self.storage
                    .transaction(|db| blobs::mark_too_large(db, address))?;
                self.transfer_moved.refused.push(address.to_owned());
            }
            // The debt goes and the address is remembered deleted. The
            // bytes stay until the edit that removed the picture
            // arrives, when the free takes them (ADR-0014 §6).
            BlobExchange::Deleted => {
                self.storage.transaction(|db| {
                    blobs::remember_deleted(db, address, now)
                })?;
            }
            // The bytes this build sealed do not hash to the address it
            // computed, or the account answered something an upload has
            // no meaning for. The row stays pending: dropping it would
            // lose the only copy there is. Named, because it is refused
            // again on every pass and nothing else would say so.
            BlobExchange::Refused => {
                self.transfer_moved.rejected.push(address.to_owned());
            }
            BlobExchange::NotYetStored => {}
        }
        Ok(None)
    }

    /// The pictures the notes name that this device holds no bytes for.
    ///
    /// Not before this session's pull has reached the end of the log
    /// (ADR-0014 §8): a note that is about to be deleted, or whose
    /// picture another device has already removed, would otherwise be
    /// downloaded on the way past.
    ///
    /// Ends `Completed` once the pass's budget is spent, the rest left
    /// for a later pass in the same order.
    async fn download_missing(
        &mut self,
        notes: &NotesNaming,
        started: i64,
    ) -> Result<Option<PassOutcome>, SyncError> {
        if !self.pulled_to_end {
            return Ok(None);
        }
        for address in self.download_queue(notes.by_note_recency()) {
            if !self.owes_download(&address)? {
                continue;
            }
            match self.fetch_blob(&address).await? {
                Downloaded::Bytes(_) => {
                    self.transfer_moved.downloaded.push(address);
                }
                Downloaded::Ended(ended) => return Ok(Some(ended)),
                _ => {}
            }
            if self.spent_budget(started) {
                return Ok(Some(PassOutcome::Completed));
            }
        }
        Ok(None)
    }

    /// What a drawing is waiting on first, and then — on a device that
    /// keeps every picture — everything else the notes name.
    ///
    /// A browser's storage is bounded, so it keeps only what something
    /// asked to draw (ADR-0014 r13).
    fn download_queue(&self, ordered: Vec<String>) -> Vec<String> {
        let (wanted, rest): (Vec<String>, Vec<String>) = ordered
            .into_iter()
            .partition(|address| self.wanted_blobs.contains_key(address));
        if !self.config.keeps_every_attachment {
            return wanted;
        }
        wanted.into_iter().chain(rest).collect()
    }

    /// Whether this address is worth one call right now.
    fn owes_download(&mut self, address: &str) -> Result<bool, SyncError> {
        if self.refused_blobs.contains(address) || self.stall_put_off(address) {
            return Ok(false);
        }
        let now = self.clock.now_millis();
        if let Some(wait) = self.wanted_blobs.get(address)
            && wait.ask_again_at > now
        {
            return Ok(false);
        }
        let row = self.storage.transaction(|db| blobs::blob(db, address))?;
        if row.is_some_and(|row| row.state == BlobState::DeletedOnAccount) {
            return Ok(false);
        }
        let held = self
            .storage
            .transaction(|db| blobs::holds_bytes(db, address))?;
        Ok(!held)
    }

    /// One `GET`, the address checked against the bytes that came back,
    /// and what each answer leaves behind.
    ///
    /// **The check is a hash of the ciphertext, before any key is
    /// tried.** Bytes that hash are kept whether or not a key here opens
    /// them: an epoch this device has not been given yet arrives later,
    /// and the picture is then drawn without a second download.
    async fn fetch_blob(
        &mut self,
        address: &str,
    ) -> Result<Downloaded, SyncError> {
        let now = self.clock.now_millis();
        let path = blob_path(address)?;
        Ok(
            match self.blob_exchange(Method::Get, &path, Vec::new()).await? {
                BlobExchange::Answered(bytes) => {
                    let actual = address_of(&bytes);
                    if actual != address {
                        self.refused_blobs.insert(address.to_owned());
                        return Ok(Downloaded::AddressMismatch { actual });
                    }
                    self.storage.transaction(|db| {
                        blobs::store_downloaded(db, address, &bytes, now)
                    })?;
                    self.wanted_blobs.remove(address);
                    self.stalled_blobs.remove(address);
                    Downloaded::Bytes(bytes)
                }
                BlobExchange::Deleted => {
                    self.storage.transaction(|db| {
                        blobs::remember_deleted(db, address, now)
                    })?;
                    self.wanted_blobs.remove(address);
                    self.stalled_blobs.remove(address);
                    Downloaded::Deleted
                }
                BlobExchange::Ended(ended) => Downloaded::Ended(ended),
                // The server answered and the bytes stalled: the failure
                // is about this address, so it is put off and the next
                // pass starts on another.
                BlobExchange::BodyLost => {
                    self.put_off_stalled(address);
                    Downloaded::Ended(PassOutcome::Unreachable)
                }
                // 404, and every other refusal a download has no meaning
                // for: the bytes may still be on their way.
                _ => {
                    self.wait_longer(address, now);
                    Downloaded::NotYetStored
                }
            },
        )
    }

    /// The next wait for an address the account has nothing at yet:
    /// twice the last one, up to [`LONGEST_WAIT_MILLIS`].
    fn wait_longer(&mut self, address: &str, now: i64) {
        let waited = match self.wanted_blobs.get(address) {
            Some(wait) if wait.waited_millis > 0 => {
                (wait.waited_millis * 2).min(LONGEST_WAIT_MILLIS)
            }
            _ => FIRST_WAIT_MILLIS,
        };
        self.wanted_blobs.insert(
            address.to_owned(),
            Wait {
                ask_again_at: now + waited,
                waited_millis: waited,
            },
        );
    }

    /// Puts off an address whose body stalled: [`FIRST_STALL_WAIT_MILLIS`],
    /// then twice the last, up to [`LONGEST_STALL_WAIT_MILLIS`].
    ///
    /// **Counted from the clock after the call**, because the stall has
    /// already spent the whole body bound: a wait counted from when the
    /// call was sent could be over before it is written down. And kept
    /// apart from what a drawing is waiting on, so a stall never moves
    /// the address to the head of the download queue.
    fn put_off_stalled(&mut self, address: &str) {
        let waited = match self.stalled_blobs.get(address) {
            Some(wait) => {
                (wait.waited_millis * 2).min(LONGEST_STALL_WAIT_MILLIS)
            }
            None => FIRST_STALL_WAIT_MILLIS,
        };
        let now = self.clock.now_millis();
        self.stalled_blobs.insert(
            address.to_owned(),
            Wait {
                ask_again_at: now + waited,
                waited_millis: waited,
            },
        );
    }

    /// Whether a stall put this address off and the wait is not over.
    fn stall_put_off(&self, address: &str) -> bool {
        let now = self.clock.now_millis();
        self.stalled_blobs
            .get(address)
            .is_some_and(|wait| wait.ask_again_at > now)
    }

    /// A 507 on an upload: the account's state, not this blob's, so the
    /// figure is read at once as the baseline a later read is judged
    /// against (ADR-0035).
    async fn record_account_full(&mut self) -> Result<(), SyncError> {
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            cursor.account_state = AccountState::Full;
            cursor.baseline = None;
            store::save_cursor(db, &cursor)
        })?;
        self.read_storage().await
    }
}
