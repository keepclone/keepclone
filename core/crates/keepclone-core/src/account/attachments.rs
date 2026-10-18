//! A note's pictures through the account: bytes in, an entry on the note
//! and a sealed blob on the device; bytes out, opened here.
//!
//! **The order of the checks is the design.** The size first, so forty
//! megabytes are refused before anything else is asked; then the type,
//! sniffed from the leading bytes and never believed from a caller,
//! because it travels on the record and a sibling reads it; then the
//! dimensions the shell measured, which ADR-0034 requires of every
//! `image/*` entry; then the pixel count, which only the dimensions can
//! answer.
//!
//! The shell measures the picture and hands the numbers in
//! ([`crate::image`]); nothing here calls back into one.
//!
//! Nothing here is a [`super::NoteOperation`]: an operation a shell can
//! run with an arbitrary string would put an address on a note with no
//! bytes behind it, which is the one thing content addressing cannot
//! recover from.

use std::collections::BTreeSet;

use keepclone_crypto::blob_envelope::{open_blob, seal_blob};
use keepclone_document::{
    AttachmentRef, Document, Edit, MetaKey, MetaValue, Note,
};
use keepclone_sync::{
    Answer, BlobState, BlobsNotOnDevice, Clock, DownloadStart, Downloaded,
    Drawings, Http, Mover, Order, OrderAnswered, Reported, Request, SyncError,
    TransferStep, Undelivered,
};

use super::{
    Account, AccountError, NoteListing, TransferMoved, TransferOutcome,
};
use crate::image::{ENVELOPE_OVERHEAD_BYTES, MAX_PIXELS, sniff_media_type};

/// What this device still owes the account, by address, as one plain
/// value read in one go: the pictures sealed here that the account has
/// not stored, and among them those it refused as too large.
///
/// An address in neither set is one this device owes nothing for —
/// stored, removed, or sealed by another device — which is why the
/// question is asked of the owed rows and not of every address.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct UndeliveredAttachments {
    /// Sealed here, not yet stored, and not refused.
    pub owed: BTreeSet<String>,
    /// Sealed here and refused by the account as past its per-blob
    /// ceiling (the server's 413, naming `blob_too_large`).
    pub too_large: BTreeSet<String>,
}

/// What a note's pictures are answered against on a card and in the
/// editor, read once for the whole answer and never once per picture.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AttachmentStanding {
    /// What this device still owes the account: each picture's delivery.
    pub undelivered: UndeliveredAttachments,
    /// Addresses the account answered deleted that this device holds no
    /// bytes for: drawn nowhere, no tile and no glyph (ADR-0014, "What a
    /// device draws"). The note's own list still names them until the
    /// edit that removed them arrives, and every write keeps it whole.
    pub deleted: BTreeSet<String>,
}

/// One step of a transfer pass: what it committed, whatever it
/// answered, and where the pass stands.
pub struct TransferStepped {
    pub moved: TransferMoved,
    pub next: Result<TransferNext, AccountError>,
}

/// How a picture's bytes are asked for: answered from this device, or a
/// download to send.
pub enum BytesStart {
    Answered(Result<Vec<u8>, AccountError>),
    /// The download, and the clock reading its answer's wait counts from;
    /// its answer goes to [`Account::attachment_bytes_answered`].
    Call {
        request: Request,
        sent_at: i64,
    },
}

/// Where a transfer pass stands after a step that did not fail.
pub enum TransferNext {
    /// This request goes out next; it borrows nothing of the account.
    Call(Request),
    Ended(TransferOutcome),
}

/// A live note naming pictures the account refused as too large, and
/// how many of its pictures that is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RefusedPictures {
    pub note_id: String,
    /// One or more: a note naming none is not one of these.
    pub count: usize,
}

impl From<Undelivered> for UndeliveredAttachments {
    fn from(undelivered: Undelivered) -> Self {
        Self {
            owed: undelivered.owed,
            too_large: undelivered.too_large,
        }
    }
}

/// The pictures the notes name that can still arrive on this device, and
/// what a sync screen says of them, read in one go: the count, the notes
/// to list, the ones whose download stalled and when the latest did, and
/// the ones the account answered "not stored" and their notes.
///
/// A picture that can never arrive is in none of it — the account
/// answered it deleted and this device holds no bytes, or its bytes did
/// not hash in this process — and one the account answered "not stored
/// yet" is counted and listed: this device cannot tell that from one on
/// its way (ADR-0014 §6).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AttachmentsNotOnDevice {
    /// Every such picture, by address.
    pub addresses: BTreeSet<String>,
    /// Every note naming one of them, by id, trashed ones included.
    pub notes: BTreeSet<String>,
    /// Those whose last download stalled after the server answered.
    pub stalled: BTreeSet<String>,
    /// When the latest of [`Self::stalled`] stalled, in Unix millis.
    pub last_stall_at: Option<i64>,
    /// Those the account answered "not stored" the last time they were
    /// asked for, none of them stalled. The last answer, not the
    /// account's present state: each may have been stored since.
    pub not_stored: BTreeSet<String>,
    /// Every note naming one of [`Self::not_stored`] and no stalled
    /// picture, by id.
    pub notes_not_stored: BTreeSet<String>,
}

impl From<BlobsNotOnDevice> for AttachmentsNotOnDevice {
    fn from(missing: BlobsNotOnDevice) -> Self {
        Self {
            addresses: missing.addresses,
            notes: missing.notes,
            stalled: missing.stalled,
            last_stall_at: missing.last_stall_at,
            not_stored: missing.not_stored,
            notes_not_stored: missing.notes_not_stored,
        }
    }
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Attaches `bytes` to an open note: checked, refused or sealed, and
    /// the entry added to the note — the blob and the edit that names it
    /// in one transaction.
    ///
    /// The attach is no undo step
    /// ([`keepclone_document::Session::add_attachment`]): until they are
    /// uploaded the sealed bytes are the only copy, and an undo taking
    /// the entry off owes no delete (ADR-0014 §5), so the transfer pass
    /// would forget them. A wrong picture goes through
    /// [`Account::remove_attachment`].
    ///
    /// `width` and `height` are what the shell's platform decoder
    /// measured, and `mime` what it called the file. The entry carries
    /// the sniffed type rather than the declared one; a disagreement is
    /// not a refusal, because a shell's cosmetic `image/jpg` must not
    /// block a valid picture.
    ///
    /// The note is the one already open, as every other edit's is, so a
    /// closed note is [`AccountError::NoteNotOpen`]. Returns the entry as
    /// it now stands on the record.
    ///
    /// Refuses with [`AccountError::AttachmentTooLarge`] for bytes over
    /// either cap and [`AccountError::PictureUnreadable`] for something
    /// no shell here can draw — before anything is sealed or written, so
    /// a refusal costs the note nothing.
    ///
    /// **A write the store refuses leaves the open note without the
    /// entry** ([`keepclone_document::Session::add_attachment_storing`]),
    /// unlike every other refused write to an open note: a later write
    /// would store the entry without its bytes. The note's undo stack is
    /// then empty (`core/doc/architecture/application-api.md`, "A
    /// refused write leaves the open note ahead of its row").
    pub fn attach_picture(
        &mut self,
        note_id: &str,
        bytes: &[u8],
        width: u32,
        height: u32,
        mime: &str,
    ) -> Result<AttachmentRef, AccountError> {
        let size = self.describe_picture(bytes, width, height, mime)?;
        let sealed = seal_blob(self.engine.keyring(), bytes)
            .map_err(|error| AccountError::Record(error.to_string()))?;
        let reference = AttachmentRef {
            hash: sealed.address.clone(),
            mime: size.media_type.to_owned(),
            width: Some(size.width),
            height: Some(size.height),
        };
        let now = self.seconds();
        let session = self
            .open_notes
            .get_mut(note_id)
            .ok_or(AccountError::NoteNotOpen)?;
        session.stamp_commits_at(now);
        let engine = &mut self.engine;
        session.add_attachment_storing(&reference, |document| {
            let address = &sealed.address;
            engine
                .write_note_with_blob(note_id, document, address, &sealed.bytes)
                .map_err(AccountError::from)
        })?;
        Ok(reference)
    }

    /// Takes the entry off an open note and queues the blob's delete in
    /// the same transaction, unless a note still names the address
    /// (ADR-0014 §5). The removal is no undo step
    /// ([`keepclone_document::Session::remove_attachment`]): the bytes go
    /// with it, so an undo putting the entry back would name a picture
    /// the account deletes.
    ///
    /// A write the store refuses leaves the entry on the open note, as
    /// [`Account::attach_picture`] leaves a refused one off: a later
    /// write would take it off with no delete queued.
    pub fn remove_attachment(
        &mut self,
        note_id: &str,
        address: &str,
    ) -> Result<Edit, AccountError> {
        let now = self.seconds();
        let session = self
            .open_notes
            .get_mut(note_id)
            .ok_or(AccountError::NoteNotOpen)?;
        session.stamp_commits_at(now);
        let engine = &mut self.engine;
        session.remove_attachment_storing(address, |document| {
            engine
                .write_note_removing_blob(note_id, document, address)
                .map_err(AccountError::from)
        })
    }

    /// The picture at `address`, opened: this device's bytes, or one
    /// download for what it does not hold —
    /// [`Account::attachment_bytes_start`] and
    /// [`Account::attachment_bytes_answered`] in one call.
    pub async fn attachment_bytes(
        &mut self,
        address: &str,
    ) -> Result<Vec<u8>, AccountError> {
        let (request, sent_at) = match self.attachment_bytes_start(address) {
            BytesStart::Answered(answered) => return answered,
            BytesStart::Call { request, sent_at } => (request, sent_at),
        };
        let answer = self.engine.http().send(request).await;
        self.attachment_bytes_answered(address, sent_at, answer)
    }

    /// The picture at `address` when this device holds it or knows it is
    /// gone, and otherwise the download to send.
    ///
    /// Every way this can fail is a variant a shell shows differently:
    /// [`AccountError::BlobNotYetStored`] draws the reserved space and
    /// asks again, [`AccountError::BlobDeleted`] does not.
    ///
    /// Asking also puts the address on what a transfer pass fetches, so
    /// a device that keeps only what it draws gets the bytes without
    /// this call being made a second time.
    ///
    /// The download's `sent_at` is the clock now: a caller that holds the
    /// ask until a download may go out calls this at that turn, after
    /// [`Account::attachment_bytes_asked`], so the time it waited is not
    /// counted as the call's.
    pub fn attachment_bytes_start(&mut self, address: &str) -> BytesStart {
        if let Some(answered) = self.held_answer(address) {
            return BytesStart::Answered(answered);
        }
        match self.engine.download_start(address) {
            Ok(DownloadStart::Call { request, sent_at }) => {
                BytesStart::Call { request, sent_at }
            }
            Ok(DownloadStart::PutOff(stalled)) => {
                BytesStart::Answered(self.opened(address, stalled))
            }
            Err(error) => BytesStart::Answered(Err(error.into())),
        }
    }

    /// The picture at `address` asked for by a caller that sends its
    /// download later: answered now when this device holds it, knows it
    /// is gone, or a stall put it off; otherwise none, and the address is
    /// on what a transfer pass fetches, as
    /// [`Account::attachment_bytes_start`] puts it there.
    pub fn attachment_bytes_asked(
        &mut self,
        address: &str,
    ) -> Option<Result<Vec<u8>, AccountError>> {
        if let Some(answered) = self.held_answer(address) {
            return Some(answered);
        }
        match self.engine.want_download(address) {
            Ok(None) => None,
            Ok(Some(stalled)) => Some(self.opened(address, stalled)),
            Err(error) => Some(Err(error.into())),
        }
    }

    /// This device's own answer for `address` when it has one, a failed
    /// read included.
    fn held_answer(
        &mut self,
        address: &str,
    ) -> Option<Result<Vec<u8>, AccountError>> {
        match self.held_bytes(address) {
            Ok(held) => held,
            Err(error) => Some(Err(error)),
        }
    }

    /// What the download sent at `sent_at` came back with, stored and
    /// opened, in transactions that read the rows again: a command or a
    /// pass may have run while it was out.
    ///
    /// **An answer that the bytes are deleted marks every open note
    /// naming them as changed**, as a transfer pass learning it does: the
    /// editor leaves the picture out from then on.
    pub fn attachment_bytes_answered(
        &mut self,
        address: &str,
        sent_at: i64,
        answer: Answer,
    ) -> Result<Vec<u8>, AccountError> {
        let downloaded =
            self.engine.download_answer(address, sent_at, answer)?;
        if matches!(downloaded, Downloaded::Deleted) {
            self.mark_open_notes_naming(&[address.to_owned()]);
        }
        self.opened(address, downloaded)
    }

    /// This device's own answer for `address`, when it has one: the
    /// bytes it holds, or the account's word that they are gone.
    fn held_bytes(
        &mut self,
        address: &str,
    ) -> Result<Option<Result<Vec<u8>, AccountError>>, AccountError> {
        if let Some(sealed) = self.engine.blob_bytes(address)? {
            return Ok(Some(self.open_held(&sealed)));
        }
        if self.engine.blob_state(address)? == Some(BlobState::DeletedOnAccount)
        {
            return Ok(Some(Err(AccountError::BlobDeleted {
                address: address.to_owned(),
            })));
        }
        Ok(None)
    }

    /// A download's answer as the bytes a shell draws, or the refusal
    /// that says why there are none.
    fn opened(
        &mut self,
        address: &str,
        downloaded: Downloaded,
    ) -> Result<Vec<u8>, AccountError> {
        match downloaded {
            Downloaded::Bytes(sealed) => self.open_held(&sealed),
            Downloaded::NotYetStored => Err(AccountError::BlobNotYetStored {
                address: address.to_owned(),
            }),
            Downloaded::Deleted => Err(AccountError::BlobDeleted {
                address: address.to_owned(),
            }),
            Downloaded::AddressMismatch { actual } => {
                Err(AccountError::BlobAddressMismatch {
                    expected: address.to_owned(),
                    actual,
                })
            }
            Downloaded::Ended(ended) => Err(ended.into()),
        }
    }

    /// One transfer pass: what the notes no longer name is let go of,
    /// what the account has not got is sent, and what this device has
    /// not got is fetched.
    ///
    /// Beside [`Account::sync_pass`] and never inside it (ADR-0014 §7).
    /// When it is due is the shell's to decide; this runs one.
    ///
    /// **An open note naming a picture the account stored, refused or
    /// answered deleted is written down as changed**, for
    /// [`Account::take_changed_open_notes`] to report: its pictures'
    /// delivery moved, or one of them is no longer drawn, so the note an
    /// editor draws did too. A download moves no note's answer and marks
    /// none.
    ///
    /// **The marks come from what the pass committed, however it
    /// answered.** A pass that ends in an error — a fault in this
    /// device's storage — keeps every upload and 413 before it, and an
    /// editor marked only on success would draw those pictures owed
    /// until a later pass completes.
    /// [`Account::last_transfer_moved`] says what that was.
    pub async fn transfer_pass(
        &mut self,
    ) -> Result<TransferOutcome, AccountError> {
        let answered = self.engine.transfer_pass().await;
        let moved = self.engine.last_transfer_moved();
        self.mark_open_notes_moved(&moved);
        Ok(answered?.into())
    }

    /// The first step of a transfer pass, as [`Account::transfer_pass`]
    /// takes it: the free and its walk, and the first request or the
    /// end. The request borrows nothing of the account; its answer goes
    /// to [`Account::transfer_answer`].
    ///
    /// Each step marks the open notes naming what it moved, as the whole
    /// pass does, so a note is reported once, by the step that moved it.
    ///
    /// While `drawings` says a drawing waits, the step starts no download
    /// ([`Drawings`]); the caller says it again at every step.
    pub fn transfer_start(&mut self, drawings: Drawings) -> TransferStepped {
        let answered = self.engine.transfer_start_beside(drawings);
        self.stepped(keepclone_sync::TransferMoved::default(), answered)
    }

    /// The step a transfer call's answer takes, and the next request or
    /// the end; beside `drawings`, as [`Account::transfer_start`].
    pub fn transfer_answer(
        &mut self,
        answer: Answer,
        drawings: Drawings,
    ) -> TransferStepped {
        let before = self.engine.last_transfer_moved();
        let answered = self.engine.transfer_answer_beside(answer, drawings);
        self.stepped(before, answered)
    }

    /// Forgets the transfer pass in flight: what its steps committed
    /// stays, the rest stays owed.
    pub fn transfer_cancel(&mut self) {
        self.engine.transfer_cancel();
    }

    /// Whether the transfer's call out is an upload of a picture this
    /// device now owes a delete of, which no note here names any more:
    /// the pass to cancel, so the bytes do not go up only to be deleted
    /// ([`keepclone_sync::SyncEngine::uploading_a_removed_blob`]). False
    /// while no upload is out, without a read.
    pub fn uploading_a_removed_picture(
        &mut self,
    ) -> Result<bool, AccountError> {
        Ok(self.engine.uploading_a_removed_blob()?)
    }

    /// Who sends a picture's upload: the engine in a transfer pass, or
    /// the shell, from orders (`keepclone_sync`'s `orders.rs`). Set once,
    /// before anything is handed out.
    pub fn set_upload_mover(&mut self, mover: Mover) {
        self.engine.set_mover(mover);
    }

    /// The pictures an order may be made of now, oldest first: owed, a
    /// note naming them, not out. None while the account is full or
    /// stopped, and none under the engine's own mover.
    pub fn orders_owed(&mut self) -> Result<Vec<String>, AccountError> {
        Ok(self.engine.orders_owed()?)
    }

    /// Those of `among` an order may still be made of, out or not.
    pub fn owed_among(
        &mut self,
        among: &BTreeSet<String>,
    ) -> Result<BTreeSet<String>, AccountError> {
        Ok(self.engine.owed_among(among)?)
    }

    /// The order for `address`, its sealed bytes in the request's body;
    /// `None` once its bytes are gone or a delete is owed. It is out only
    /// once [`Account::order_out`] says so.
    pub fn order_of(
        &mut self,
        address: &str,
    ) -> Result<Option<Order>, AccountError> {
        Ok(self.engine.order_of(address)?)
    }

    pub fn order_out(&mut self, address: &str) {
        self.engine.order_out(address);
    }

    pub fn orders_out(&self) -> BTreeSet<String> {
        self.engine.orders_out()
    }

    pub fn has_orders_out(&self) -> bool {
        self.engine.has_orders_out()
    }

    /// Takes `address` off the orders out; whether it was out.
    pub fn cancel_order(&mut self, address: &str) -> bool {
        self.engine.cancel_order(address)
    }

    /// Takes every order out, and answers what was.
    pub fn cancel_every_order(&mut self) -> Vec<String> {
        self.engine.cancel_every_order()
    }

    /// The orders out whose pictures a removal, a delete forever or a
    /// pulled delete has left owing a delete. No read while none is out.
    pub fn orders_owing_delete(&mut self) -> Result<Vec<String>, AccountError> {
        Ok(self.engine.orders_owing_delete()?)
    }

    /// The shell's start report: which of the orders it holds stay out,
    /// and which are for a picture no longer owed.
    pub fn take_report(
        &mut self,
        held: &[String],
    ) -> Result<Reported, AccountError> {
        Ok(self.engine.take_report(held)?)
    }

    /// The answer an order got, read as a pass reads its own upload's;
    /// `None` for an address not out. The open notes naming what it
    /// moved are marked, as a transfer step marks them.
    pub fn order_answer(
        &mut self,
        address: &str,
        answer: Answer,
    ) -> Result<Option<OrderAnswered>, AccountError> {
        let answered = self.engine.order_answer(address, answer)?;
        if let Some(answered) = &answered {
            self.mark_open_notes_moved(&answered.moved);
        }
        Ok(answered)
    }

    /// Ends every picture's wait, keeping its length: what a person's
    /// *Sync now* asks for. A picture told "not yet" and one whose
    /// download stalled are asked for on the next transfer pass; one
    /// whose bytes did not hash, or refused as too large, is not.
    pub fn end_picture_waits(&mut self) {
        self.engine.end_picture_waits();
    }

    /// Ends one picture's waits, keeping their length: what a person's
    /// tap on its tile asks for. The drawing that follows asks for it at
    /// once; every other picture waits as it did. A string that is not a
    /// content address is refused, as a drawing of it is.
    pub fn end_picture_wait(
        &mut self,
        address: &str,
    ) -> Result<(), AccountError> {
        Ok(self.engine.end_picture_wait(address)?)
    }

    /// What a step moved, the open notes naming it marked, and where the
    /// pass stands.
    fn stepped(
        &mut self,
        before: keepclone_sync::TransferMoved,
        answered: Result<TransferStep, SyncError>,
    ) -> TransferStepped {
        let moved = moved_since(&before, self.engine.last_transfer_moved());
        self.mark_open_notes_moved(&moved);
        let next = match answered {
            Ok(TransferStep::Call(request)) => Ok(TransferNext::Call(request)),
            Ok(TransferStep::Ended(outcome)) => {
                Ok(TransferNext::Ended(outcome.into()))
            }
            Err(error) => Err(error.into()),
        };
        TransferStepped {
            moved: moved.into(),
            next,
        }
    }

    /// Every open note naming a picture whose answer `moved` changed:
    /// stored, refused or deleted on the account.
    fn mark_open_notes_moved(&mut self, moved: &keepclone_sync::TransferMoved) {
        self.mark_open_notes_naming(&moved.uploaded);
        self.mark_open_notes_naming(&moved.refused);
        self.mark_open_notes_naming(&moved.deleted);
    }

    /// Every open note naming one of `addresses` joins the notes a pass
    /// changed.
    fn mark_open_notes_naming(&mut self, addresses: &[String]) {
        if addresses.is_empty() {
            return;
        }
        for (note_id, session) in &self.open_notes {
            let names_one = session
                .document()
                .attachments()
                .iter()
                .any(|entry| addresses.contains(&entry.hash));
            if names_one {
                self.changed_open_notes.insert(note_id.clone());
            }
        }
    }

    /// What this device still owes the account, as of this call: one read of
    /// the blob table, whatever the number of pictures asked about.
    pub fn undelivered_attachments(
        &mut self,
    ) -> Result<UndeliveredAttachments, AccountError> {
        Ok(self.engine.undelivered_blobs()?.into())
    }

    /// What a card and the editor answer every picture against, as of
    /// this call: two reads of the blob table, whatever the number of
    /// pictures asked about.
    pub fn attachment_standing(
        &mut self,
    ) -> Result<AttachmentStanding, AccountError> {
        Ok(AttachmentStanding {
            undelivered: self.undelivered_attachments()?,
            deleted: self.engine.deleted_blobs_not_held()?,
        })
    }

    /// The live notes naming a picture the account refused as too large,
    /// each with how many of its pictures that is, in id order; empty
    /// when there are none. A trashed note is left out: nothing can be
    /// done about it in the trash, and a restore brings it back here.
    ///
    /// Asks the blob table first, and reads no note unless a refused row
    /// exists. Then it reads only the notes that may name one: the
    /// status is read after every writing command, and a walk of every
    /// note there would be one per keystroke for as long as a picture
    /// stays refused, which can be for good.
    pub fn notes_with_refused_attachments(
        &mut self,
    ) -> Result<Vec<RefusedPictures>, AccountError> {
        if !self.engine.holds_refused_blobs()? {
            return Ok(Vec::new());
        }
        let refused = self.engine.undelivered_blobs()?.too_large;
        Ok(self
            .notes_maybe_naming_undelivered(true)?
            .into_iter()
            .filter(|listing| !is_trashed(&listing.note))
            .filter_map(|listing| refused_in(listing, &refused))
            .collect())
    }

    /// The notes naming a picture this device sealed and the account has
    /// neither stored nor refused, trashed ones included, in id order;
    /// empty when nothing is owed. A trashed note's picture still goes
    /// up, so it is still waiting.
    ///
    /// Asks the blob table first and reads no note while nothing is
    /// owed, as [`Account::notes_with_refused_attachments`] does, and
    /// then only the notes that may name an owed picture. An open note
    /// is read from its session: its row grows with every keystroke, and
    /// this runs after each one.
    pub fn notes_with_owed_attachments(
        &mut self,
    ) -> Result<Vec<String>, AccountError> {
        if !self.engine.owes_uploads()? {
            return Ok(Vec::new());
        }
        let owed = self.engine.undelivered_blobs()?.owed;
        Ok(self
            .notes_maybe_naming_undelivered(false)?
            .into_iter()
            .filter(|listing| names_one_of(&listing.note, &owed))
            .map(|listing| listing.id)
            .collect())
    }

    /// The notes that may name a picture this device still owes —
    /// refused as too large when `too_large` — in id order, as
    /// [`Account::notes`] lists them: a superset, from a query over the
    /// device's index rather than a walk of every note
    /// ([`keepclone_sync::SyncEngine::notes_maybe_naming_undelivered`]).
    /// Which of them name one is read off each note, as the walk read it.
    fn notes_maybe_naming_undelivered(
        &mut self,
        too_large: bool,
    ) -> Result<Vec<NoteListing>, AccountError> {
        let held = self.engine.notes_maybe_naming_undelivered(too_large)?;
        self.listed(held)
    }

    /// How many pictures the notes on this device name that can still
    /// arrive: [`Account::missing_attachments`]' addresses, counted. A
    /// count, because an entry carries no size.
    pub fn attachments_not_on_device(&mut self) -> Result<usize, AccountError> {
        Ok(self.engine.attachments_not_on_device()?)
    }

    /// The pictures the notes on this device name that can still arrive,
    /// the notes naming them, and which stalled and when: what a sync
    /// screen says, from the one query the count runs and the engine's
    /// memory of its stalls. A picture the account answered deleted with
    /// no bytes here, and one whose bytes did not hash, are left out.
    pub fn missing_attachments(
        &mut self,
    ) -> Result<AttachmentsNotOnDevice, AccountError> {
        Ok(self.engine.blobs_not_on_device()?.into())
    }

    /// Those of `note_ids` in the trash, in id order: each read by its
    /// key from the index, the open one from its session, so asking for a
    /// few reads a few and decodes only a note the index misses. What the
    /// sync screen needs of a note whose picture the account has not
    /// stored, whose way out differs in the trash, where the note takes
    /// no edits.
    pub fn trashed_among(
        &mut self,
        note_ids: &BTreeSet<String>,
    ) -> Result<Vec<String>, AccountError> {
        let held = self.engine.held_notes_among(note_ids)?;
        Ok(self
            .listed(held)?
            .into_iter()
            .filter(|listing| is_trashed(&listing.note))
            .map(|listing| listing.id)
            .collect())
    }

    fn open_held(&mut self, sealed: &[u8]) -> Result<Vec<u8>, AccountError> {
        open_blob(self.engine.keyring(), sealed).map_err(|error| {
            AccountError::PictureUnreadable {
                reason: error.to_string(),
            }
        })
    }

    /// The largest picture that still seals to a blob the server said it
    /// stores: its number less what the envelope adds, since the server
    /// counts the sealed blob and this check counts the picture.
    ///
    /// Taken as it comes, both ways: a number below the envelope refuses
    /// every picture, because the rule is the server's limit and the
    /// pixel cap already bounds what a device decodes.
    fn largest_picture_bytes(&self) -> Result<usize, AccountError> {
        let max_blob_bytes = self.engine.max_blob_bytes()?;
        let max_blob_bytes =
            usize::try_from(max_blob_bytes).unwrap_or(usize::MAX);
        Ok(max_blob_bytes.saturating_sub(ENVELOPE_OVERHEAD_BYTES))
    }

    /// The three questions asked of raw bytes, in the order that refuses
    /// the cheapest way first.
    ///
    /// The declared `mime` decides nothing: it is read into the reason a
    /// refusal carries, so a bug report says what the shell believed it
    /// was handing over.
    fn describe_picture(
        &self,
        bytes: &[u8],
        width: u32,
        height: u32,
        mime: &str,
    ) -> Result<DescribedPicture, AccountError> {
        let limit_bytes = self.largest_picture_bytes()?;
        if bytes.len() > limit_bytes {
            return Err(AccountError::AttachmentTooLarge {
                size_bytes: bytes.len(),
                limit_bytes,
            });
        }
        let media_type = sniff_media_type(bytes).ok_or_else(|| {
            AccountError::PictureUnreadable {
                reason: format!(
                    "the shell called it {mime}; the bytes are not a \
                     picture any shell here draws"
                ),
            }
        })?;
        if width == 0 || height == 0 {
            return Err(AccountError::PictureUnreadable {
                reason: "the picture has no area to lay out".to_owned(),
            });
        }
        let pixels = u64::from(width) * u64::from(height);
        if pixels > MAX_PIXELS {
            return Err(AccountError::PictureTooManyPixels {
                pixels,
                limit_pixels: MAX_PIXELS,
            });
        }
        Ok(DescribedPicture {
            media_type,
            width,
            height,
        })
    }
}

/// What a pass moved after `before`: the engine's lists only grow while
/// a pass runs, so what a step added is what follows the lengths it
/// found.
fn moved_since(
    before: &keepclone_sync::TransferMoved,
    after: keepclone_sync::TransferMoved,
) -> keepclone_sync::TransferMoved {
    let tail = |list: Vec<String>, from: usize| -> Vec<String> {
        list.into_iter().skip(from).collect()
    };
    keepclone_sync::TransferMoved {
        uploaded: tail(after.uploaded, before.uploaded.len()),
        refused: tail(after.refused, before.refused.len()),
        rejected: tail(after.rejected, before.rejected.len()),
        downloaded: tail(after.downloaded, before.downloaded.len()),
        deleted: tail(after.deleted, before.deleted.len()),
    }
}

/// Bytes that have been looked at and may be attached.
struct DescribedPicture {
    media_type: &'static str,
    width: u32,
    height: u32,
}

/// How many of the listed note's pictures are among `refused`, or
/// nothing when none is.
fn refused_in(
    listing: NoteListing,
    refused: &BTreeSet<String>,
) -> Option<RefusedPictures> {
    let count = listing
        .note
        .attachments
        .iter()
        .filter(|entry| refused.contains(&entry.hash))
        .count();
    (count > 0).then_some(RefusedPictures {
        note_id: listing.id,
        count,
    })
}

fn names_one_of(note: &Note, addresses: &BTreeSet<String>) -> bool {
    note.attachments
        .iter()
        .any(|entry| addresses.contains(&entry.hash))
}

/// Whether the note stands in the trash, read from its stamp as the
/// views read it (ADR-0013).
fn is_trashed(note: &Note) -> bool {
    matches!(
        note.meta.get(&MetaKey::TrashedAt),
        Some(MetaValue::Integer(_))
    )
}
