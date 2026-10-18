//! A picture's upload handed to the shell as an order, and the answer the
//! shell brings back read as the engine reads its own.
//!
//! ```text
//! mover     who sends an upload: the engine, through its Http port, in a
//!           transfer pass (`transfer.rs`); or the shell, which sends
//!           each order and answers it here
//! owed      what an order may be made of: a pending row a note names,
//!           no delete owed, not refused as too large, not out; none
//!           while the account is full or stopped
//! out       the orders the shell holds, by address, with the instant
//!           each was handed out; in memory only
//! answer    blob_answer and record_upload, the pass's own two, outside
//!           any pass
//! ```
//!
//! **The engine keeps every decision; the shell carries bytes.** Which
//! answer is a success, a retry, a mark or the account's state is the
//! same reading a pass makes of its own upload. What is out is not
//! stored: the shell's start report says again what it holds.
//!
//! No file is read or written here. The bytes go out in the order's
//! request; writing them where the shell reads them is the caller's.

use std::collections::BTreeSet;
use std::mem;

use crate::SyncError;
use crate::blobs;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::Answer;
use crate::note_index::{self, Walker};
use crate::ports::{Clock, Http, Method, Request};
use crate::status::{AccountState, PassOutcome};
use crate::transfer::{AfterUpload, TransferMoved};
use crate::wire::blob_path;

/// Who sends a picture's upload.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Mover {
    /// The engine, through its own [`Http`] port, in a transfer pass.
    #[default]
    Engine,
    /// The shell: the engine hands each upload out as an [`Order`] and
    /// reads the answer the shell brings back
    /// ([`SyncEngine::order_answer`]). A pass sends no upload.
    Shell,
}

/// One upload handed out: the `PUT` exactly as a pass would send it,
/// its body the picture's sealed bytes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Order {
    pub address: String,
    pub request: Request,
}

/// What an order's answer did: the pictures it moved, and whether
/// anything else stops.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OrderAnswered {
    pub moved: TransferMoved,
    pub ended: OrderEnded,
}

/// How an order's answer ends, as the one-upload pass it stands for
/// would end.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OrderEnded {
    /// Read and written: stored, refused, deleted, or not read. Nothing
    /// else stops.
    Taken,
    /// A 507: the account is full, and its storage is read on the next
    /// record pass ([`SyncEngine::read_storage_on_next_push`]). Every
    /// other order is the caller's to cancel: nothing goes out while
    /// the account is full.
    AccountFull,
    /// No route, a 5xx or a 429, or a body lost after the headers: the
    /// picture stays owed, and goes again at the next hand-out.
    Failed(PassOutcome),
    /// A 401 or a 426, recorded as the account's state: every order is
    /// the caller's to cancel.
    Ended(PassOutcome),
}

/// What a start report leaves: the orders the shell holds that stay
/// out, and those it holds for a picture no longer owed.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Reported {
    pub kept: Vec<String>,
    pub not_owed: Vec<String>,
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Sets who sends a picture's upload. The out set is left as it is:
    /// a caller sets the mover once, before anything is handed out.
    pub fn set_mover(&mut self, mover: Mover) {
        self.mover = mover;
    }

    pub fn mover(&self) -> Mover {
        self.mover
    }

    /// Every picture an order may be made of now, oldest first: a
    /// pending row a note names, owing no delete, not refused as too
    /// large and not out. None under the engine's own mover, and none
    /// while the account is full or stopped, as a pass sends none.
    ///
    /// **The notes are walked only when a pending row is not out**: a
    /// pass under the shell's mover asks this every five seconds, and
    /// most of the time every owed picture is already out or none is.
    pub fn orders_owed(&mut self) -> Result<Vec<String>, SyncError> {
        let out = self.orders_out();
        self.owed_where(|address| !out.contains(address))
    }

    /// Those of `among` an order may be made of now, out or not: what a
    /// pass of the engine's own would still send. A picture stored, taken
    /// off its note, refused as too large, or past an account that takes
    /// no upload is not among them.
    pub fn owed_among(
        &mut self,
        among: &BTreeSet<String>,
    ) -> Result<BTreeSet<String>, SyncError> {
        let owed = self.owed_where(|address| among.contains(address))?;
        Ok(owed.into_iter().collect())
    }

    /// The pending rows `keep` admits that a note names and no delete is
    /// owed for, oldest first; none under the engine's own mover, and
    /// none while the account is full or stopped.
    fn owed_where(
        &mut self,
        keep: impl Fn(&str) -> bool,
    ) -> Result<Vec<String>, SyncError> {
        if self.mover == Mover::Engine || self.takes_no_orders()? {
            return Ok(Vec::new());
        }
        let candidates: Vec<String> = self
            .storage
            .transaction(blobs::pending)?
            .into_iter()
            .map(|row| row.address)
            .filter(|address| keep(address))
            .collect();
        if candidates.is_empty() {
            return Ok(Vec::new());
        }
        let named = self.addresses_notes_name()?;
        let owed = |db: &_| {
            let mut owed = Vec::new();
            for address in candidates.iter().filter(|it| named.contains(*it)) {
                if !blobs::owes_delete(db, address)? {
                    owed.push(address.clone());
                }
            }
            Ok(owed)
        };
        self.storage.transaction(owed)
    }

    /// The order for `address`, its bytes read now; `None` when this
    /// device no longer holds them or owes the address a delete. Does
    /// not put it out: [`SyncEngine::order_out`] does, once the caller
    /// has placed the bytes where the shell reads them.
    pub fn order_of(
        &mut self,
        address: &str,
    ) -> Result<Option<Order>, SyncError> {
        let held = self.storage.transaction(|db| {
            if blobs::owes_delete(db, address)? {
                return Ok(None);
            }
            blobs::bytes_of(db, address)
        })?;
        let Some(bytes) = held else { return Ok(None) };
        let path = blob_path(address)?;
        Ok(Some(Order {
            address: address.to_owned(),
            request: self.blob_request(Method::Put, &path, bytes),
        }))
    }

    /// `address` is out with the shell from now: what its 410 is
    /// remembered at.
    pub fn order_out(&mut self, address: &str) {
        let now = self.clock.now_millis();
        self.orders_out.insert(address.to_owned(), now);
    }

    /// The addresses out with the shell.
    pub fn orders_out(&self) -> BTreeSet<String> {
        self.orders_out.keys().cloned().collect()
    }

    pub fn has_orders_out(&self) -> bool {
        !self.orders_out.is_empty()
    }

    /// Takes `address` off the orders out; whether it was out.
    pub fn cancel_order(&mut self, address: &str) -> bool {
        self.orders_out.remove(address).is_some()
    }

    /// Takes every order out, and answers what was.
    pub fn cancel_every_order(&mut self) -> Vec<String> {
        mem::take(&mut self.orders_out).into_keys().collect()
    }

    /// The orders out whose pictures this device now owes a delete of: a
    /// removal, a note deleted forever here, or a pulled delete has left
    /// no note naming them. Their bytes would go up only to be deleted.
    /// No read while nothing is out.
    pub fn orders_owing_delete(&mut self) -> Result<Vec<String>, SyncError> {
        if self.orders_out.is_empty() {
            return Ok(Vec::new());
        }
        let out = self.orders_out();
        self.storage.transaction(|db| {
            let mut owing = Vec::new();
            for address in out {
                if blobs::owes_delete(db, &address)? {
                    owing.push(address);
                }
            }
            Ok(owing)
        })
    }

    /// The shell's start report: of the orders it holds, those a picture
    /// is still owed for stay out, from now, and the rest are not owed.
    /// The out set is rebuilt from the report alone, since the shell is
    /// what holds the orders.
    ///
    /// While the account is full or stopped no picture is owed an
    /// order, so every one held is not owed, a kept answer with it.
    pub fn take_report(
        &mut self,
        held: &[String],
    ) -> Result<Reported, SyncError> {
        self.orders_out.clear();
        let owed: BTreeSet<String> = self.orders_owed()?.into_iter().collect();
        let mut reported = Reported::default();
        for address in held {
            if owed.contains(address) {
                self.order_out(address);
                reported.kept.push(address.clone());
            } else {
                reported.not_owed.push(address.clone());
            }
        }
        Ok(reported)
    }

    /// The answer the shell brought back to the order for `address`,
    /// read as a pass reads its own upload's answer, in transactions
    /// that read the row again. `None`, with nothing written, for an
    /// address not out: a cancelled order's late answer, or one from
    /// before the start report.
    ///
    /// A 410 is remembered at the instant the order went out. An answer
    /// whose reading fails on this device's storage stays out, so the
    /// shell's next report brings it again.
    pub fn order_answer(
        &mut self,
        address: &str,
        answer: Answer,
    ) -> Result<Option<OrderAnswered>, SyncError> {
        let Some(&handed_out_at) = self.orders_out.get(address) else {
            return Ok(None);
        };
        let exchange = self.blob_answer(answer)?;
        let mut moved = TransferMoved::default();
        let after =
            self.record_upload(address, handed_out_at, exchange, &mut moved)?;
        self.orders_out.remove(address);
        let ended = match after {
            AfterUpload::Continue => OrderEnded::Taken,
            AfterUpload::ReadStorage => {
                self.read_storage_on_next_push();
                OrderEnded::AccountFull
            }
            AfterUpload::Failed(failed) => OrderEnded::Failed(failed),
            AfterUpload::Ended(ended) => OrderEnded::Ended(ended),
        };
        Ok(Some(OrderAnswered { moved, ended }))
    }

    /// Whether no picture may be handed out now: the account is full, or
    /// stopped for a sign-out or an upgrade.
    fn takes_no_orders(&mut self) -> Result<bool, SyncError> {
        Ok(self.account_state()? != AccountState::Ok)
    }

    /// Every address the notes name, the open one read from the kept
    /// copy, as a pass's free reads them.
    fn addresses_notes_name(&mut self) -> Result<BTreeSet<String>, SyncError> {
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        note_index::walked(
            &mut self.storage,
            walker,
            blobs::addresses_notes_name,
        )
    }
}
