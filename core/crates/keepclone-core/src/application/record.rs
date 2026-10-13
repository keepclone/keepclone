//! The record pass, parked at the network: the core serves commands
//! while a pass pulls and pushes (ADR-0038, "One writer, and what it
//! serialises").
//!
//! ```text
//! SyncPass  the first step in the dispatch — the quarantine, the first
//!           call — and Accepted at once; the request is parked for the
//!           binding to take (`calls.rs`)
//! SyncNow   a full account's storage read made due on the next push,
//!           every picture's wait ended and a transfer due at once, then
//!           SyncPass: a person's tap reads without the floor
//!           (READ_WHILE_FULL_EVERY_MILLIS) and tries every picture now
//! arrived   the next step: its transactions, the open notes brought up
//!           to what it stored, its events and its activity, and the
//!           next call or the end: PassFinished, last
//! continued the next piece of a sync's seal or compaction, a step like
//!           any other, after a call that sent nothing
//! ```
//!
//! **A piece's turn is a call.** A sync seals and compacts in pieces
//! with nothing sent between them (`keepclone-sync`'s `pass.rs`), and
//! the next piece is parked on a call that answers as soon as it is
//! polled (`calls.rs`, `continue_call`). A binding spawns it as it spawns
//! any call, and its answer joins the inbox behind every command already
//! there, so a keystroke sent while 500 owed notes are sealed waits for
//! the piece that was running, not for the seal.
//!
//! **A pass does not empty the trash**; the core's clock does
//! (`trash.rs`). A step that applied rows, and a pass's end, only mark
//! the trash's instant to be read again: a pull may bring a note trashed
//! long ago elsewhere, a restore, or a row the quarantine releases.
//!
//! **Every step ends in the open notes' refresh**, with no wait between
//! the transaction and it: a page that rewrote an open note is merged
//! into the session, a fork reset reopens the session and renews its
//! view log, and a tombstone drops it, before the next command is
//! served. What a step raises is what moved in it, so the icon says the
//! pass is downloading while its pages come in (ADR-0032 §4).
//!
//! One record pass is in flight at a time: a `SyncPass` or a `SyncNow`
//! sent meanwhile is answered `Accepted` and starts nothing, and the
//! schedule says a pass is in flight until the running one ends.

use keepclone_sync::{Answer, Clock, Http, RecordPass, Request};

use super::calls::{Call, continue_call, next_ticket};
use super::messages::{CoreEvent, PassEnded, Reply};
use super::status::activity_of;
use super::{Application, Origin, outcome_of, refusal};
use crate::account::{
    AccountError, PassMoved, PassOutcome, RecordNext, RecordStepped,
};

/// The record pass in flight, between two of its steps.
pub(super) struct RecordInFlight {
    /// The `SyncPass` or `SyncNow` that started it, which its
    /// [`CoreEvent::PassFinished`] names.
    command_id: u32,
    /// The call out. An answer carrying another is a cancelled pass's.
    ticket: u64,
    /// The call, until the binding takes it.
    call: Option<RecordCall>,
    /// The call out is a push: a batch of this device's rows on its way,
    /// which is the activity while it is out (ADR-0032 §4).
    pushing: bool,
    /// The first of its steps' open-note refreshes that failed. It does
    /// not stop the pass; the pass's end answers it, after the engine's
    /// own error, as a pass whose refresh failed always has.
    refresh_failed: Option<AccountError>,
}

impl RecordInFlight {
    pub(super) fn pushing(&self) -> bool {
        self.pushing
    }
}

/// What the record pass in flight waits on.
enum RecordCall {
    /// A request for the server.
    Request(Request),
    /// Its next piece, behind the commands waiting
    /// ([`super::calls::continue_call`]).
    Continue,
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// [`super::Command::SyncPass`]: the first step, and `Accepted`; only
    /// `Accepted` while a pass is already in flight.
    ///
    /// Stamped as it is dispatched rather than when it ends, so a slow
    /// pass does not push the next one out by its own duration — which
    /// is what the Dart tick stamped at its top.
    pub(super) fn sync_pass(
        &mut self,
        command_id: u32,
    ) -> (Reply, Vec<CoreEvent>) {
        if self.sync.record.is_some() {
            return (Reply::Accepted, Vec::new());
        }
        let now = self.account.now_millis();
        self.sync.last_pass_at = Some(now);
        self.sync.last_tried_at = Some(now);
        let stepped = self.account.record_start(RecordPass::Sync);
        let before = PassMoved::default();
        let events = self.after_record_step(command_id, before, None, stepped);
        (Reply::Accepted, events)
    }

    /// [`super::Command::SyncNow`]: a full account's storage read made
    /// due on the next push, every picture's wait ended and a transfer
    /// made due at once, and then exactly what `SyncPass` does.
    ///
    /// What is asked for belongs to no one pass: the engine forgets when
    /// the storage was last read, and whichever push comes next reads.
    /// So a tap that joins a running pass is served by that pass's push
    /// when it has not happened yet, and by the next pass's otherwise.
    ///
    /// **The transfer is made due, not started here**, as the return to
    /// the front makes one due: the schedule read after this command
    /// names it at once, and the shell sends it as it sends any. So this
    /// command still ends in at most one `PassFinished`, the record
    /// pass's. A transfer in flight is not cut off — an upload half sent
    /// would be lost — and asks for the pictures it has not reached yet;
    /// the next is due as it ends.
    pub(super) fn sync_now(
        &mut self,
        command_id: u32,
    ) -> (Reply, Vec<CoreEvent>) {
        self.account.read_storage_on_next_push();
        self.account.end_picture_waits();
        self.sync.last_transfer_at = None;
        self.sync_pass(command_id)
    }

    /// The answer to the record pass's call: its next step and the
    /// events it raised.
    pub(super) fn record_arrived(&mut self, answer: Answer) -> Vec<CoreEvent> {
        let Some(in_flight) = self.sync.record.take() else {
            return Vec::new();
        };
        let before = self.account.last_pass_moved();
        let stepped = self.account.record_answer(answer);
        let (command_id, failed) =
            (in_flight.command_id, in_flight.refresh_failed);
        self.after_record_step(command_id, before, failed, stepped)
    }

    /// The record pass's continue came back: its next piece, and the
    /// events that step raised.
    pub(super) fn record_continued(&mut self) -> Vec<CoreEvent> {
        let Some(in_flight) = self.sync.record.take() else {
            return Vec::new();
        };
        let before = self.account.last_pass_moved();
        let stepped = self.account.record_continue();
        let (command_id, failed) =
            (in_flight.command_id, in_flight.refresh_failed);
        self.after_record_step(command_id, before, failed, stepped)
    }

    /// The ticket of the call the record pass in flight waits on; none
    /// while no pass is.
    pub(super) fn record_ticket(&self) -> Option<u64> {
        self.sync.record.as_ref().map(|in_flight| in_flight.ticket)
    }

    /// Cancels the record pass in flight: what its steps committed
    /// stays — each page with its cursor — and the rest stays owed, a
    /// batch whose ack is dropped sent again under the same change ids.
    /// Its call's answer, if it comes, finds another ticket. How the last
    /// pass ended is left as it was: a cancel is neither.
    pub(super) fn cancel_record(&mut self) -> Vec<CoreEvent> {
        let Some(in_flight) = self.sync.record.take() else {
            return Vec::new();
        };
        self.account.record_cancel();
        vec![CoreEvent::PassFinished {
            command_id: in_flight.command_id,
            ended: PassEnded::Cancelled,
        }]
    }

    /// Ends the record pass in flight whose call ended without an answer
    /// ([`Application::call_lost`]). The engine is told as for a cancel —
    /// what the steps committed stays, the rest stays owed, a batch sent
    /// again under the same change ids — and the pass then ends as a step
    /// that failed on this device does: the attempt recorded, its log
    /// line, the status restated, and `PassFinished` refused, last.
    pub(super) fn record_lost(&mut self) -> Vec<CoreEvent> {
        let Some(in_flight) = self.sync.record.take() else {
            return Vec::new();
        };
        let before = self.account.last_pass_moved();
        self.account.record_cancel();
        let stepped = RecordStepped {
            next: Err(AccountError::CallLost),
            applied: false,
            refreshed: Ok(()),
        };
        let (command_id, failed) =
            (in_flight.command_id, in_flight.refresh_failed);
        self.after_record_step(command_id, before, failed, stepped)
    }

    /// What a step leaves behind: the activity it earned, the pass
    /// parked on its next call or ended, and its events in the fixed
    /// order, the pass's end last.
    ///
    /// A step that applied another device's delete of a note whose
    /// picture is going up cancels the transfer: that pass's end comes
    /// after the step's other events and before this pass's own. The
    /// log's line for the pass's ending, when it is worth one, comes
    /// first.
    fn after_record_step(
        &mut self,
        command_id: u32,
        before: PassMoved,
        refresh_failed: Option<AccountError>,
        stepped: RecordStepped,
    ) -> Vec<CoreEvent> {
        self.say_if_settings_set_aside();
        self.report_record_step(before);
        let refresh_failed = refresh_failed.or(stepped.refreshed.err());
        let ended = match stepped.next {
            Ok(RecordNext::Call(request)) => {
                let call = RecordCall::Request(request);
                self.park_record(command_id, call, refresh_failed);
                None
            }
            Ok(RecordNext::Continue) => {
                let call = RecordCall::Continue;
                self.park_record(command_id, call, refresh_failed);
                None
            }
            Ok(RecordNext::Ended(outcome)) => {
                Some(self.record_ended(outcome, refresh_failed))
            }
            Err(error) => Some(self.record_refused(error)),
        };
        let stopped = self.stop_upload_of_removed_picture();
        let mut events = self.sync.take_lines();
        events.extend(self.record_events(stepped.applied || ended.is_some()));
        events.extend(stopped);
        if let Some(ended) = ended {
            events.push(CoreEvent::PassFinished { command_id, ended });
        }
        events
    }

    /// The log's line for a settings record the step set aside, when it
    /// did: the first step of a pass or the flush, before its ending.
    pub(super) fn say_if_settings_set_aside(&mut self) {
        if self.account.take_settings_set_aside() {
            self.sync.say_settings_set_aside();
        }
    }

    /// The activity the step's own work earned: rows it stored on the
    /// account are `Uploading`, rows another device wrote that it
    /// applied are `Downloading`, each held for the floor. A push out is
    /// `Uploading` while it is ([`super::sync::SyncState::activity`]).
    fn report_record_step(&mut self, before: PassMoved) {
        let moved = self.account.last_pass_moved();
        let received = moved.received.saturating_sub(before.received);
        let sent = moved.sent.saturating_sub(before.sent);
        let now = self.account.now_millis();
        self.sync.report(activity_of(received, sent), now);
    }

    fn park_record(
        &mut self,
        command_id: u32,
        call: RecordCall,
        refresh_failed: Option<AccountError>,
    ) {
        self.sync.record = Some(RecordInFlight {
            command_id,
            ticket: next_ticket(),
            call: Some(call),
            pushing: self.account.record_pushing(),
            refresh_failed,
        });
    }

    /// A pass that ran to its end, recorded as the attempt the status
    /// reads — refused, when one of its refreshes failed — with whether
    /// its pull drained, and the last successful sync if it was one.
    fn record_ended(
        &mut self,
        outcome: PassOutcome,
        refresh_failed: Option<AccountError>,
    ) -> PassEnded {
        if let Some(error) = refresh_failed {
            return self.record_refused(error);
        }
        let outcome = outcome_of(outcome);
        self.sync.record_finished(outcome);
        self.record_pulled();
        self.stamp_a_successful_sync();
        PassEnded::Record { outcome }
    }

    fn record_refused(&mut self, error: AccountError) -> PassEnded {
        self.sync.record_refusal(&error);
        self.record_pulled();
        let failure = refusal(error);
        PassEnded::Refused { failure }
    }

    /// The download failed when the pass ended before its pull drained,
    /// whatever ended it.
    fn record_pulled(&mut self) {
        self.sync.last_pull_failed = !self.account.last_pass_moved().drained;
    }

    /// What a step raises, in the fixed order: the views whose cards
    /// moved, the open notes it moved, the labels if it moved them, the
    /// copies a fork made, the deleted notes a refused delete brought
    /// back, and the status last.
    ///
    /// **The notes brought back are named by the next record step**,
    /// whichever pass or flush fetched them: the engine keeps them until
    /// taken, and the flush's own events take none
    /// ([`Application::pulled`]).
    ///
    /// **The views are rebuilt only after a step that applied rows**, and
    /// at the pass's end: a step that sent a delete, acked a push or read
    /// the storage changes no card, and a reprojection reads the notes
    /// written since, and every note when the labels moved. The open
    /// notes are asked every step: the refresh
    /// knows which moved, and one that nothing reached costs no decode.
    fn record_events(&mut self, reproject: bool) -> Vec<CoreEvent> {
        let mut events = Vec::new();
        if reproject {
            self.trash_due_may_move();
            events.extend(self.reproject(Origin::Remote));
        }
        events.extend(self.changed_notes(Origin::Remote));
        events.extend(self.announce_labels());
        events.extend(self.raise_notices());
        events.extend(self.returned_notes());
        events.extend(self.restate());
        events
    }

    /// One [`CoreEvent::DeletedNotesReturned`] naming every note a refused
    /// delete brought back since the last step, or none. A read that
    /// fails names nothing: the notes are in place, and the next command
    /// reading the account fails where it can be answered.
    fn returned_notes(&mut self) -> Option<CoreEvent> {
        let note_ids = self.account.take_returned_notes().ok()?;
        if note_ids.is_empty() {
            return None;
        }
        Some(CoreEvent::DeletedNotesReturned { note_ids })
    }
}

impl<H: Http + Clone + 'static, C: Clock + Clone + 'static> Application<H, C> {
    /// The call the record pass in flight is waiting to make, once.
    pub(super) fn take_record_call(&mut self) -> Option<Call> {
        let in_flight = self.sync.record.as_mut()?;
        let call = in_flight.call.take()?;
        let ticket = in_flight.ticket;
        Some(match call {
            RecordCall::Request(request) => self.call(ticket, request),
            RecordCall::Continue => continue_call(ticket),
        })
    }
}
