//! The picture uploads handed to the shell under its mover: the file
//! copies, the start report, each answer, and the cancels.
//!
//! ```text
//! hand-out  at the start report, at a transfer pass and at an attach:
//!           every owed picture not out, its sealed bytes written to a
//!           file copy, one UploadsOrdered among the command's events
//! report    UploadsHeld, once per Start or open: what the shell holds
//!           stays out, a kept answer is taken, the rest is cancelled,
//!           every owed picture not held is handed out, every file no
//!           order names is removed
//! answer    UploadAnswered: the engine's reading of an upload, outside
//!           any pass, then what a one-upload pass would leave behind
//! cancel    a picture let go of; a 507, 401 or 426; the account let go
//!           of; a Start with no account open
//! ```
//!
//! **The core keeps every rule; the shell carries bytes.** The engine
//! decides what is owed and what an answer means (`keepclone_sync`'s
//! `orders.rs`); this file writes and removes the file copies, which the
//! engine may not, and says to the shell what moved.
//!
//! A file copy is written under a temporary name and renamed onto its
//! address, so a copy written again — a picture handed out again after a
//! cancel — never truncates the file the shell's sender may still be
//! reading.

use std::collections::BTreeSet;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use keepclone_sync::{
    Answer, BodyBound, Carries, Clock, Http, Mover, Order, OrderEnded,
    RequestBounds, Response, Unreachable,
};

use super::messages::{
    CancelledUploads, Command, CoreEvent, HeldUpload, Operation, OrderBounds,
    OrderHeader, PassOutcome, Reply, UploadAnswer, UploadMover, UploadOrder,
};
use super::status::activity_of;
use super::transfer::count;
use super::{Application, outcome_of, refusal};
use crate::account::AccountError;
use crate::secret::SecretString;
use crate::storage::StorageError;

/// The most of an answer's body the core reads; a shell sends no more.
/// The core reads only an `{"error": ...}` body from an upload's answer,
/// and a proxy's page can be large.
pub(super) const LONGEST_ANSWER_BODY_BYTES: usize = 64 * 1024;

/// What the application keeps under the shell's mover.
pub(super) struct ShellUploads {
    /// Where the file copies are written.
    directory: PathBuf,
    /// The shell's start report has come since the last `Start` or the
    /// open: until it does, nothing is handed out and no answer is read.
    reported: bool,
    /// An answer ended signed out, and the session has not yet acted on
    /// it ([`Application::take_signed_out_by_an_answer`]).
    signed_out: bool,
}

impl ShellUploads {
    /// The state for `mover`; `None` for the core's own.
    pub(super) fn under(mover: &UploadMover) -> Option<Self> {
        match mover {
            UploadMover::Core => None,
            UploadMover::Shell { directory } => Some(Self {
                directory: PathBuf::from(directory),
                reported: false,
                signed_out: false,
            }),
        }
    }
}

/// Whether the command attaches a picture: what makes its upload go now.
pub(super) fn attaches_a_picture(command: &Command) -> bool {
    matches!(
        command,
        Command::Edit {
            operation: Operation::AttachPicture { .. },
            ..
        }
    )
}

/// Every order dropped where no account is open under the shell's mover:
/// a `Start` or a sign-out that finds none. The directory is emptied and
/// the shell told to drop whatever it still holds, since an order exists
/// only from an open account in this process, and a cancel raised while
/// no isolate listened was lost. Nothing under the core's own mover.
pub(super) fn dropped_with_no_account(mover: &UploadMover) -> Vec<CoreEvent> {
    match ShellUploads::under(mover) {
        Some(uploads) => {
            remove_files_but(&uploads.directory, &BTreeSet::new());
            vec![every_order_cancelled()]
        }
        None => Vec::new(),
    }
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// The shell restarted: nothing counts as out, and nothing goes out
    /// until its next report rebuilds what it holds.
    pub(super) fn restart_uploads(&mut self) {
        let Some(uploads) = self.uploads.as_mut() else {
            return;
        };
        uploads.reported = false;
        self.account.cancel_every_order();
    }

    /// A picture was attached. Under the shell's mover it is handed out
    /// in the same command: a pass may be out on its downloads for its
    /// whole budget, and a shell may start its sender only while the app
    /// is in front. Under the core's own a transfer is due at once.
    pub(super) fn picture_attached(&mut self) -> Vec<CoreEvent> {
        if self.uploads.is_none() {
            self.sync.last_transfer_at = None;
            return Vec::new();
        }
        let orders = self.hand_out_now();
        let mut events = self.sync.take_lines();
        events.extend(orders);
        events
    }

    /// [`Command::UploadsHeld`]: the shell's start report.
    ///
    /// An order held for a picture still owed stays out, and its kept
    /// answer is taken, in the order held; the rest are cancelled. Every
    /// owed picture the shell does not hold is then handed out, whatever
    /// the lifecycle, and every file no order out names is removed — a
    /// copy left by a crash between its write and its rename among them.
    pub(super) fn uploads_held(
        &mut self,
        held: Vec<HeldUpload>,
    ) -> (Reply, Vec<CoreEvent>) {
        if self.uploads.is_none() {
            return (Reply::Done, Vec::new());
        }
        let before = self.account.attachment_standing().ok();
        let addresses: Vec<String> =
            held.iter().map(|entry| entry.address.clone()).collect();
        let reported = match self.account.take_report(&addresses) {
            Ok(reported) => reported,
            Err(error) => return refused(error, Vec::new()),
        };
        if let Some(uploads) = self.uploads.as_mut() {
            uploads.reported = true;
        }
        let mut events = self.cancelled(reported.not_owed);
        for entry in held {
            let Some(answer) = entry.answer else { continue };
            match self.answer_order(&entry.address, answer) {
                Ok(cancels) => events.extend(cancels.unwrap_or_default()),
                Err(error) => return refused(error, events),
            }
        }
        events.extend(self.hand_out_now());
        self.remove_files_no_order_names();
        events.extend(self.after_answers(before));
        (Reply::Done, events)
    }

    /// [`Command::UploadAnswered`]: one order's answer, read as the core
    /// reads an upload it sent, and what it moved said as a transfer
    /// step says it. An address not out, and any answer before the
    /// report, writes nothing and raises nothing.
    pub(super) fn upload_answered(
        &mut self,
        address: &str,
        answer: UploadAnswer,
    ) -> (Reply, Vec<CoreEvent>) {
        if !self.uploads.as_ref().is_some_and(|it| it.reported) {
            return (Reply::Done, Vec::new());
        }
        let before = self.account.attachment_standing().ok();
        match self.answer_order(address, answer) {
            Ok(None) => (Reply::Done, Vec::new()),
            Ok(Some(cancels)) => {
                let mut events = cancels;
                events.extend(self.after_answers(before));
                (Reply::Done, events)
            }
            Err(error) => refused(error, Vec::new()),
        }
    }

    /// Whether an answer ended signed out since the session last asked:
    /// the server's drop is the session's to run, as after a pass that
    /// ended signed out. Asked once per command; it forgets as it says.
    pub(crate) fn take_signed_out_by_an_answer(&mut self) -> bool {
        self.uploads
            .as_mut()
            .is_some_and(|uploads| std::mem::take(&mut uploads.signed_out))
    }

    /// Every owed picture not out handed to the shell: each one's file
    /// copy written, then put out, and one [`CoreEvent::UploadsOrdered`]
    /// for them all; nothing before the report, or while the account is
    /// full or stopped.
    ///
    /// A copy that cannot be written leaves its picture owed and not
    /// out, and its failure on this device is kept against the picture,
    /// for whatever ends next to write in the transfer's slot
    /// ([`Application::write_transfer_beside_uploads`]); the rest wait for
    /// the next hand-out, since a full disk refuses them all.
    pub(super) fn hand_out(&mut self) -> Vec<CoreEvent> {
        let Some(directory) = self.reported_directory() else {
            return Vec::new();
        };
        let owed = match self.account.orders_owed() {
            Ok(owed) => owed,
            Err(error) => {
                self.sync.record_transfer_refusal(&error);
                return Vec::new();
            }
        };
        let mut orders = Vec::new();
        for address in owed {
            match self.order_written(&directory, &address) {
                Ok(Some(order)) => {
                    self.account.order_out(&address);
                    orders.push(order);
                }
                Ok(None) => {}
                Err(error) => {
                    self.sync.note_upload_refusal(&address, &error);
                    break;
                }
            }
        }
        match orders.is_empty() {
            true => Vec::new(),
            false => vec![CoreEvent::UploadsOrdered { orders }],
        }
    }

    /// [`Application::hand_out`] where no pass follows to write the slot,
    /// an attach's and a report's: a copy that could not be written is
    /// written to it now.
    fn hand_out_now(&mut self) -> Vec<CoreEvent> {
        let noted = self.sync.upload_failures_noted();
        let orders = self.hand_out();
        if self.sync.upload_failures_noted() != noted {
            self.upload_failure_stands();
        }
        orders
    }

    /// Cancels every order out whose picture now owes a delete, and
    /// removes its file. A read that fails leaves them out and raises
    /// nothing, as the pass's own check does: the read is of this
    /// device's database, and a late answer writes nothing that matters,
    /// since the row owes a delete.
    pub(super) fn cancel_removed_orders(&mut self) -> Vec<CoreEvent> {
        let Ok(owing) = self.account.orders_owing_delete() else {
            return Vec::new();
        };
        for address in &owing {
            self.account.cancel_order(address);
        }
        self.cancelled(owing)
    }

    /// The account is being let go of, at a sign-out or the server's
    /// drop: every order is cancelled and the directory emptied, before
    /// the tables are. The shell is told to drop every order it holds,
    /// those the core no longer counts as out included.
    pub(super) fn let_go_of_orders(&mut self) -> Vec<CoreEvent> {
        self.account.cancel_every_order();
        match &self.uploads {
            Some(uploads) => {
                remove_files_but(&uploads.directory, &BTreeSet::new());
                vec![every_order_cancelled()]
            }
            None => Vec::new(),
        }
    }

    /// One order's answer read, and what it leaves behind: its file
    /// gone, the activity it earned, the transfer's slot written as a
    /// pass of that one upload would end it, and the cancels it calls
    /// for. `None` for an address not out.
    ///
    /// **A pass of one upload is the measure**: the status after an
    /// answer reads as it reads after the same answer to an upload the
    /// core sent. A 507 cancels every other order, since nothing goes out
    /// while the account is full; a 401 or a 426 cancels them all, and a
    /// 401 is the session's to act on.
    fn answer_order(
        &mut self,
        address: &str,
        answer: UploadAnswer,
    ) -> Result<Option<Vec<CoreEvent>>, AccountError> {
        let answered = self.account.order_answer(address, answer_of(answer))?;
        let Some(answered) = answered else {
            return Ok(None);
        };
        self.remove_file_copy(address);
        let now = self.account.now_millis();
        let uploaded = count(answered.moved.uploaded.len());
        self.sync.report(activity_of(0, uploaded), now);
        let rejected = answered.moved.rejected.len();
        let (ended, rejected, cancels) = match answered.ended {
            OrderEnded::Taken => (PassOutcome::Completed, rejected, false),
            OrderEnded::AccountFull => (PassOutcome::Completed, 0, true),
            OrderEnded::Failed(failed) => (outcome_of(failed.into()), 0, false),
            OrderEnded::Ended(ended) => (outcome_of(ended.into()), 0, true),
        };
        if ended == PassOutcome::SignedOut
            && let Some(uploads) = self.uploads.as_mut()
        {
            uploads.signed_out = true;
        }
        if !self.sync.note_upload_answer(address, ended, rejected) {
            self.write_transfer_beside_uploads(ended, rejected);
        }
        let cancelled = match cancels {
            true => self.account.cancel_every_order(),
            false => Vec::new(),
        };
        Ok(Some(self.cancelled(cancelled)))
    }

    /// Writes the transfer's slot for an attempt that ended as `ended`
    /// with `rejected` uploads refused: a pass, or an order's answer.
    ///
    /// **A clean ending does not clear a failure an upload still owed
    /// met.** A pass of the core's own would send that picture again
    /// and fail again, so its failure stays in the slot until that
    /// picture's next answer, or until it is owed no more — stored,
    /// taken off its note, past a full account — when the clean ending
    /// is written. Under the core's own mover no upload failure is kept,
    /// and every ending is written as it is.
    pub(super) fn write_transfer_beside_uploads(
        &mut self,
        ended: PassOutcome,
        rejected: usize,
    ) {
        let clean = ended == PassOutcome::Completed && rejected == 0;
        if clean && self.upload_failure_stands() {
            return;
        }
        self.sync.record_transfer(ended, rejected);
    }

    /// Writes the latest failure an upload still owed met, the failures
    /// of pictures owed no more forgotten first; whether one stands. A
    /// read that fails keeps every failure, which errs towards the louder
    /// status.
    fn upload_failure_stands(&mut self) -> bool {
        let failing = self.sync.failing_uploads();
        if failing.is_empty() {
            return false;
        }
        let owed = match self.account.owed_among(&failing) {
            Ok(owed) => owed,
            Err(_) => failing,
        };
        self.sync.keep_upload_failures(&owed);
        self.sync.rewrite_latest_upload_failure()
    }

    /// What answers leave behind, in the order a transfer step raises
    /// it: the log's lines, the views whose cards moved, the open notes
    /// whose pictures moved, and the status last.
    fn after_answers(
        &mut self,
        before: Option<crate::account::AttachmentStanding>,
    ) -> Vec<CoreEvent> {
        let pictures_moved = self.pictures_moved(before);
        let mut events = self.sync.take_lines();
        events.extend(self.transferred(Vec::new(), pictures_moved));
        events
    }

    /// The order for `address`, its bytes in a file copy; `None` when no
    /// order can be made of it any more.
    fn order_written(
        &mut self,
        directory: &Path,
        address: &str,
    ) -> Result<Option<UploadOrder>, AccountError> {
        let Some(order) = self.account.order_of(address)? else {
            return Ok(None);
        };
        let written = write_file_copy(directory, address, &order.request.body);
        let file_path = written.map_err(file_copy_refusal)?;
        Ok(Some(upload_order(order, &file_path)))
    }

    /// The directory, once the report has come; `None` before it, and
    /// under the core's own mover.
    fn reported_directory(&self) -> Option<PathBuf> {
        self.uploads
            .as_ref()
            .filter(|uploads| uploads.reported)
            .map(|uploads| uploads.directory.clone())
    }

    /// The files of `addresses` removed, and one cancel naming them; no
    /// event for none.
    fn cancelled(&mut self, addresses: Vec<String>) -> Vec<CoreEvent> {
        if addresses.is_empty() {
            return Vec::new();
        }
        for address in &addresses {
            self.remove_file_copy(address);
        }
        let cancelled = CancelledUploads::Listed { addresses };
        vec![CoreEvent::UploadsCancelled { cancelled }]
    }

    /// Removes the file copy of `address`. A removal that fails leaves
    /// the file to the next report's sweep or the next emptying: no
    /// order names it, so no shell sends it.
    fn remove_file_copy(&self, address: &str) {
        if let Some(uploads) = &self.uploads {
            let _ = fs::remove_file(uploads.directory.join(address));
        }
    }

    fn remove_files_no_order_names(&self) {
        if let Some(uploads) = &self.uploads {
            remove_files_but(&uploads.directory, &self.account.orders_out());
        }
    }
}

/// A refusal of a report or an answer, for a fault on this device: the
/// shell keeps what it sent for its next report.
fn refused(
    error: AccountError,
    events: Vec<CoreEvent>,
) -> (Reply, Vec<CoreEvent>) {
    let failure = refusal(error);
    (Reply::Refused { failure }, events)
}

fn every_order_cancelled() -> CoreEvent {
    CoreEvent::UploadsCancelled {
        cancelled: CancelledUploads::Every,
    }
}

/// The answer as the engine's port would have answered it, its body cut
/// to what the core reads.
fn answer_of(answer: UploadAnswer) -> Answer {
    match answer {
        UploadAnswer::Response { status, mut body } => {
            body.truncate(LONGEST_ANSWER_BODY_BYTES);
            Ok(Response { status, body })
        }
        UploadAnswer::NotConnected => Err(Unreachable::NotConnected),
        UploadAnswer::BeforeHeaders => Err(Unreachable::BeforeHeaders),
        UploadAnswer::AfterHeaders => Err(Unreachable::AfterHeaders),
    }
}

/// The order a shell is handed: the request without its body, the
/// `Authorization` value apart as a secret, and the native adapter's
/// bounds for an upload of its length.
fn upload_order(order: Order, file_path: &Path) -> UploadOrder {
    let request = order.request;
    let length = request.body.len();
    let mut authorization = SecretString::default();
    let mut headers = Vec::new();
    for (name, value) in request.headers {
        if name.eq_ignore_ascii_case("Authorization") {
            authorization = SecretString::from(value);
        } else {
            headers.push(OrderHeader { name, value });
        }
    }
    UploadOrder {
        address: order.address,
        url: request.url,
        headers,
        authorization,
        file_path: file_path.to_string_lossy().into_owned(),
        length: count(length),
        bounds: bounds_for(length),
    }
}

/// The bounds the native adapter holds an upload of `length` bytes to
/// (`RequestBounds::default`): what the core's own mover would give it.
fn bounds_for(length: usize) -> OrderBounds {
    let bounds = RequestBounds::default();
    let body = match bounds.body_for(Carries::Upload) {
        BodyBound::Whole(bound) | BodyBound::EachRead(bound) => bound,
    };
    OrderBounds {
        connect_millis: millis(bounds.connect),
        headers_millis: millis(bounds.headers_for(Carries::Upload, length)),
        body_millis: millis(body),
    }
}

fn millis(bound: Duration) -> u32 {
    u32::try_from(bound.as_millis()).unwrap_or(u32::MAX)
}

/// Writes `bytes` as the file copy of `address` in `directory`, made if
/// missing: under a temporary name first, then renamed onto the address.
fn write_file_copy(
    directory: &Path,
    address: &str,
    bytes: &[u8],
) -> io::Result<PathBuf> {
    fs::create_dir_all(directory)?;
    let path = directory.join(address);
    let partial = directory.join(format!("{address}.partial"));
    fs::write(&partial, bytes)?;
    fs::rename(&partial, &path)?;
    Ok(path)
}

/// A full disk is its own cause in the status, as SQLite's is; anything
/// else is a fault on this device.
fn file_copy_refusal(error: io::Error) -> AccountError {
    match error.kind() {
        io::ErrorKind::StorageFull => {
            AccountError::Storage(StorageError::DeviceFull)
        }
        _ => AccountError::FileCopy(error.to_string()),
    }
}

/// Removes every file in `directory` not named in `kept`. A directory
/// that is not there has nothing to remove, and a file that will not go
/// is left to the next sweep.
fn remove_files_but(directory: &Path, kept: &BTreeSet<String>) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        if !kept.contains(name.to_string_lossy().as_ref()) {
            let _ = fs::remove_file(entry.path());
        }
    }
}

/// The engine's mover for the application's.
pub(super) fn engine_mover(mover: &UploadMover) -> Mover {
    match mover {
        UploadMover::Core => Mover::Engine,
        UploadMover::Shell { .. } => Mover::Shell,
    }
}
