//! The device's session: which of three phases it is in, what each one
//! accepts, and the one entry point every command goes through.
//!
//! [`crate::Application`] exists only once there is an open account, and
//! every act of the lifecycle happens before that. A second vocabulary
//! for the time before would give a shell two APIs and a bridge two
//! entry points — which is what the message-shaped rule exists to
//! prevent. So the session sits in front of the application and hands it
//! what belongs to it.
//!
//! The specification is
//! `core/doc/architecture/application-api.md` and
//! `core/doc/architecture/account.md`.

use std::mem;

use keepclone_sync::{Clock, Http, NativeHttp};

use super::calls::parks;
use super::messages::{
    Command, CoreEvent, Failure, NoAccountCause, PassEnded, PassOutcome, Phase,
    Reply, ServerDescription, UploadMover,
};
use super::orders::dropped_with_no_account;
use super::{Answering, Application, Arrival, Call};
use crate::account::SystemClock;
use crate::device::account_settings_id;
use crate::enrolment::{
    Enrolment, EnrolmentError, create_account_over, server_info_over,
};
use crate::ports::{
    DEVICE_TOKEN_ENTRY, KEYRING_ENTRY, SecureStore, SecureStoreError,
};
use crate::server_address::{completion_of, verdict_on};
use crate::storage::Storage;

/// A device's whole life on an account, as one dispatch.
///
/// `H` and `C` default to the platform's, so a binding names this crate
/// and nothing behind it; a browser worker and every test hand in their
/// own. The defaults are safe only because this type is behind the same
/// native `cfg` as [`Application`]: `SystemTime::now()` *compiles* for
/// `wasm32-unknown-unknown` and panics when called, so a browser build
/// that took the default would be green and dead.
///
/// Every port is held by the session rather than by what it is holding,
/// because a session outlives both doors: it rebuilds an [`Enrolment`]
/// when it leaves the open phase.
pub struct Session<
    S: SecureStore + Clone,
    H: Http + Clone = NativeHttp,
    C: Clock + Clone + 'static = SystemClock,
> {
    held: Held<S, H, C>,
    phase: Phase,
    http: H,
    secrets: S,
    clock: C,
    /// The replies of parked commands not yet taken: those whose calls
    /// came back, and those an account closing under them refused.
    answers: Vec<(u64, Reply)>,
    /// Who sends a picture's upload, for every account this session
    /// opens; the core's own unless [`Session::moving_uploads`] says
    /// otherwise.
    mover: UploadMover,
}

/// What the session is holding: the lifecycle, or the open account.
enum Held<S: SecureStore, H: Http, C: Clock + Clone + 'static> {
    Closed(Enrolment<H, S>),
    /// Boxed because an open account is several times the size of the
    /// lifecycle beside it, and the session holds one of these per
    /// process.
    Open(Box<Application<H, C>>),
    /// The hole a [`mem::replace`] leaves between taking one half out and
    /// putting the other back. Every transition puts something back,
    /// whether it succeeded or was refused: each step of the way in hands
    /// the database back with its error, and the way out cannot fail once
    /// the account is let go of. A command that meets this is a defect,
    /// answered [`Failure::Internal`].
    Moving,
}

impl<S: SecureStore + Clone> Session<S> {
    /// Over the platform's HTTP client and clock.
    ///
    /// A store that cannot be reached here is an error and not a fourth
    /// phase: a platform outage is not a place a shell routes to.
    pub fn new(storage: Storage, secrets: S) -> Result<Self, EnrolmentError> {
        Self::new_with(storage, secrets, NativeHttp::new(), SystemClock)
    }
}

impl<S, H, C> Session<S, H, C>
where
    S: SecureStore + Clone,
    H: Http + Clone + 'static,
    C: Clock + Clone + 'static,
{
    /// As [`Session::new`], over the ports given by name.
    pub fn new_with(
        storage: Storage,
        secrets: S,
        http: H,
        clock: C,
    ) -> Result<Self, EnrolmentError> {
        let enrolment = Enrolment::new(storage, http.clone(), secrets.clone())?;
        Ok(Self {
            held: Held::Closed(enrolment),
            phase: Phase::NoAccount { cause: None },
            http,
            secrets,
            clock,
            answers: Vec::new(),
            mover: UploadMover::Core,
        })
    }

    /// The same session with `mover` sending the picture uploads of every
    /// account it opens. Chosen when the core is started, as the
    /// database is: one process holds one session.
    pub fn moving_uploads(mut self, mover: UploadMover) -> Self {
        self.mover = mover;
        self
    }

    /// One command, answered now or parked on its call, and every event
    /// it raised.
    ///
    /// A command that does not fit the phase is refused rather than
    /// attempted, so nothing it would have written is written. What fits
    /// is either answered here or handed to the [`Application`]
    /// unchanged ([`Application::serve`]).
    pub async fn serve(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Answering, Vec<CoreEvent>) {
        if let Some(failure) = self.out_of_phase(&command) {
            return (Answering::now(refused(failure)), Vec::new());
        }
        if parks(&command) {
            return self.delegate_parked(command_id, command).await;
        }
        let (reply, events) = self.dispatch_now(command_id, command).await;
        (Answering::now(reply), events)
    }

    /// One command, its answer, and every event it raised, a parked
    /// command's call driven here to its answer: the whole command in
    /// one call, for a caller that has nothing else to serve meanwhile.
    pub async fn dispatch(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        let (answering, mut events) = self.serve(command_id, command).await;
        let parked = match answering {
            Answering::Now(reply) => return (*reply, events),
            Answering::Later { parked } => parked,
        };
        loop {
            if let Some(reply) = self.take_answer(parked) {
                return (reply, events);
            }
            let Some(call) = self.take_call_for(parked) else {
                // A drawing answered at its turn leaves a reply, no call.
                let reply = self.take_answer(parked);
                return (reply.unwrap_or_else(|| refused(lost())), events);
            };
            events.extend(self.arrived(call.await).await);
        }
    }

    async fn dispatch_now(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        match command {
            Command::Start => self.start(command_id).await,
            Command::Phase => (Reply::Phase { phase: self.phase }, Vec::new()),
            Command::ServerInfo { base_url } => {
                (self.server_info(&base_url).await, Vec::new())
            }
            Command::AddressVerdict { typed } => {
                (address_verdict(&typed), Vec::new())
            }
            Command::CreateAccount {
                base_url,
                plain_http_confirmed,
            } => {
                let created =
                    self.create_account(&base_url, plain_http_confirmed);
                (created.await, Vec::new())
            }
            Command::Enrol {
                base_url,
                api_key,
                secret,
                plain_http_confirmed,
            } => {
                let secret = secret.as_ref().map(|secret| secret.reveal());
                let api_key = api_key.reveal();
                self.join(&base_url, api_key, secret, plain_http_confirmed)
                    .await
            }
            Command::RestoreKeysAndEnrol {
                base_url,
                api_key,
                plain_http_confirmed,
            } => {
                let api_key = api_key.reveal();
                self.repair_and_join(&base_url, api_key, plain_http_confirmed)
                    .await
            }
            Command::Open { app_version } => self.open(&app_version).await,
            Command::SignOut => self.sign_out().await,
            other => self.delegate(command_id, other).await,
        }
    }

    /// The whole routing rule: what each phase accepts, and what it
    /// answers a command that does not fit.
    ///
    /// `Enrol` while merely enrolled is allowed on purpose — it is how a
    /// device moves to another account, and the enrolment already
    /// decides what that does to the database.
    ///
    /// An open account refuses every way onto an account, `CreateAccount`
    /// with them: an account made there could not be joined without
    /// signing out of this one first.
    fn out_of_phase(&self, command: &Command) -> Option<Failure> {
        if matches!(
            command,
            Command::Start
                | Command::Phase
                | Command::ServerInfo { .. }
                | Command::AddressVerdict { .. }
                | Command::SignOut
        ) {
            return None;
        }
        let joins = matches!(
            command,
            Command::Enrol { .. } | Command::RestoreKeysAndEnrol { .. }
        );
        match self.phase {
            Phase::NoAccount { .. } => match command {
                Command::CreateAccount { .. } => None,
                _ if joins => None,
                _ => Some(Failure::NoAccount),
            },
            Phase::Enrolled => match command {
                Command::Open { .. } => None,
                _ if joins => None,
                _ => Some(Failure::AccountNotOpen),
            },
            Phase::Open => match command {
                Command::Open { .. } => Some(Failure::AccountAlreadyOpen),
                Command::CreateAccount { .. } => {
                    Some(Failure::AccountAlreadyOpen)
                }
                _ if joins => Some(Failure::AccountAlreadyOpen),
                _ => None,
            },
        }
    }

    /// The shell is (re)starting: the phase is read off what the device
    /// holds, and an open account drops every view it was holding.
    ///
    /// This is the secret-store read per launch; only an `Open` refused
    /// because the keyring or the token is missing reads again
    /// (`resettled_after`). [`Command::Phase`] answers what this
    /// settled, because a store that changed underneath the process is
    /// a shell that restarted.
    async fn start(&mut self, command_id: u32) -> (Reply, Vec<CoreEvent>) {
        let settled = match self.settle().await {
            Ok(settled) => settled,
            Err(error) => return (refused(store_refusal(error)), Vec::new()),
        };
        // An open account's own `Start` seals what an editor holds open,
        // so it is the half that can refuse. Its refusal is the answer,
        // and the phase is left where it was: the account is still open,
        // with every editor closed, and the next `Start` settles it.
        //
        // What it announces is carried through: a shell that restarted
        // learns the status and every unacknowledged notice here, and a
        // session that swallowed those events would leave it waiting
        // for a change to hear anything at all.
        let announced = match &mut self.held {
            Held::Open(application) => {
                let (reply, events) =
                    application.dispatch(command_id, Command::Start).await;
                if matches!(reply, Reply::Refused { .. }) {
                    return (reply, events);
                }
                events
            }
            // A shell restarting with no account open drops every order
            // it still holds: none can be out.
            _ => dropped_with_no_account(&self.mover),
        };
        let mut events = self.moved_to(settled);
        events.extend(announced);
        (Reply::Started, events)
    }

    /// Which phase what this device holds adds up to.
    ///
    /// A device holding the keyring, the token and a database bound to
    /// an account is enrolled; one missing any of the three is not —
    /// which is also what a keychain that lost the keyring looks like,
    /// and is treated the same on purpose. Which one is missing is what
    /// says whether the server dropped it ([`phase_holding`]).
    async fn settle(&mut self) -> Result<Phase, SecureStoreError> {
        let Held::Closed(enrolment) = &self.held else {
            return Ok(self.phase);
        };
        let bound = account_settings_id(enrolment.storage())
            .ok()
            .flatten()
            .is_some();
        let keyring = self.secrets.read(KEYRING_ENTRY).await?.is_some();
        let token = self.secrets.read(DEVICE_TOKEN_ENTRY).await?.is_some();
        Ok(phase_holding(bound, keyring, token))
    }

    /// Records the phase, and announces it exactly when it moved — the
    /// cause included, so a sign-out after the server's drop is
    /// announced although the phase stays `NoAccount`.
    fn moved_to(&mut self, phase: Phase) -> Vec<CoreEvent> {
        if self.phase == phase {
            return Vec::new();
        }
        self.phase = phase;
        vec![CoreEvent::PhaseChanged { phase }]
    }

    async fn server_info(&self, base_url: &str) -> Reply {
        match server_info_over(&self.http, base_url).await {
            Ok(info) => Reply::ServerDescribed {
                server: described(&info),
            },
            Err(error) => refused(enrolment_refusal(error)),
        }
    }

    async fn create_account(
        &self,
        base_url: &str,
        plain_http_confirmed: bool,
    ) -> Reply {
        let creating =
            create_account_over(&self.http, base_url, plain_http_confirmed);
        match creating.await {
            Ok(created) => Reply::AccountCreated {
                account_id: created.account_id,
                api_key: created.api_key,
            },
            Err(error) => refused(enrolment_refusal(error)),
        }
    }

    /// Puts this device on an account, with the secret the user typed.
    async fn join(
        &mut self,
        base_url: &str,
        api_key: &str,
        secret: Option<&str>,
        plain_http_confirmed: bool,
    ) -> (Reply, Vec<CoreEvent>) {
        let mut enrolment = match self.closed() {
            Ok(enrolment) => enrolment,
            Err(failure) => return (refused(failure), Vec::new()),
        };
        let joining =
            enrolment.enrol(base_url, api_key, secret, plain_http_confirmed);
        let joined = joining.await;
        self.held = Held::Closed(enrolment);
        self.enrolled(joined)
    }

    /// Puts key material the server lost back, and enrols on the
    /// repaired account.
    async fn repair_and_join(
        &mut self,
        base_url: &str,
        api_key: &str,
        plain_http_confirmed: bool,
    ) -> (Reply, Vec<CoreEvent>) {
        let mut enrolment = match self.closed() {
            Ok(enrolment) => enrolment,
            Err(failure) => return (refused(failure), Vec::new()),
        };
        let repairing =
            enrolment.restore_keys(base_url, api_key, plain_http_confirmed);
        let joined = repairing.await;
        self.held = Held::Closed(enrolment);
        self.enrolled(joined)
    }

    fn enrolled(
        &mut self,
        joined: Result<crate::Enrolled, EnrolmentError>,
    ) -> (Reply, Vec<CoreEvent>) {
        match joined {
            Ok(enrolled) => {
                let events = self.moved_to(Phase::Enrolled);
                (
                    Reply::Enrolled {
                        account_id: enrolled.account_id,
                        device_id: enrolled.device_id,
                    },
                    events,
                )
            }
            Err(error) => (refused(enrolment_refusal(error)), Vec::new()),
        }
    }

    /// Opens the account and bootstraps it, which is one act: a freshly
    /// enrolled device has to make that call, and offline is one of the
    /// outcomes it reports rather than a failure.
    ///
    /// **A first sync that ended signed out is the server's drop, in
    /// this answer.** The phase moves from `Enrolled` straight to
    /// `NoAccount { cause: SignedOut }` and `Open` is never announced:
    /// an account shown open here would read as synced while no pass
    /// can run. That is also how a launch over the engine's own record
    /// of the refusal ends, which answers without asking the server.
    ///
    /// **A refused open leaves the session as it found it**: the database
    /// comes back with the refusal, so the next command — another `Open`,
    /// `SignOut`, `Start` — is answered as if this one had not been
    /// tried ([`Session::resettled_after`] for the phase).
    async fn open(&mut self, app_version: &str) -> (Reply, Vec<CoreEvent>) {
        let enrolment = match mem::replace(&mut self.held, Held::Moving) {
            Held::Closed(enrolment) => enrolment,
            other => {
                self.held = other;
                return (refused(lost()), Vec::new());
            }
        };
        let opening =
            enrolment.open_account_or_back(app_version, self.clock.clone());
        match opening.await {
            Ok(opened) => {
                let application = Application::new(opened.account)
                    .moving_uploads(&self.mover);
                self.held = Held::Open(Box::new(application));
                let bootstrap = super::outcome_of(opened.bootstrap);
                let events = match bootstrap {
                    PassOutcome::SignedOut => {
                        self.the_server_signed_this_device_out().await
                    }
                    _ => self.moved_to(Phase::Open),
                };
                (Reply::Opened { bootstrap }, events)
            }
            Err(refused_open) => {
                let (storage, error) = *refused_open;
                self.held = Held::Closed(self.lifecycle_over(storage));
                let events = self.resettled_after(&error).await;
                (refused(enrolment_refusal(error)), events)
            }
        }
    }

    /// The phase after a refused open, read again only when the refusal
    /// says an entry `Enrolled` stands on is missing.
    ///
    /// The keyring or the token gone is what [`Session::settle`] reads,
    /// and the phase moves to where that device stands, announced once.
    /// Any other refusal leaves `Enrolled` and reads nothing: right after
    /// a keychain that did not answer, a second read would wait as long
    /// again. A read that is itself refused leaves the phase too; the
    /// reply is the open's refusal either way.
    async fn resettled_after(
        &mut self,
        error: &EnrolmentError,
    ) -> Vec<CoreEvent> {
        let missing = matches!(
            error,
            EnrolmentError::KeyringNotHeld | EnrolmentError::NotEnrolled
        );
        if !missing {
            return Vec::new();
        }
        match self.settle().await {
            Ok(phase) => self.moved_to(phase),
            Err(_) => Vec::new(),
        }
    }

    /// The lifecycle over a database the session takes back, on the
    /// session's own ports.
    fn lifecycle_over(&self, storage: Storage) -> Enrolment<H, S> {
        Enrolment::over_migrated(
            storage,
            self.http.clone(),
            self.secrets.clone(),
        )
    }

    /// Both secret-store entries gone and every table emptied, from
    /// whichever phase it was asked in.
    ///
    /// On a device with no account it succeeds and changes nothing:
    /// removing an entry that is not there is not an error, so a
    /// sign-out run twice is a sign-out.
    ///
    /// Every picture order is cancelled and its file gone before the
    /// tables are emptied: by the account let go of when one is open,
    /// and here when none is.
    async fn sign_out(&mut self) -> (Reply, Vec<CoreEvent>) {
        let was_open = matches!(self.held, Held::Open(_));
        let (mut enrolment, mut events) = match self.closing() {
            Ok(closed) => closed,
            Err(failure) => return (refused(failure), Vec::new()),
        };
        if !was_open {
            events.extend(dropped_with_no_account(&self.mover));
        }
        let done = enrolment.sign_out().await;
        self.held = Held::Closed(enrolment);
        match done {
            Ok(()) => {
                events.extend(self.moved_to(Phase::NoAccount { cause: None }));
                (Reply::Done, events)
            }
            Err(error) => (refused(enrolment_refusal(error)), events),
        }
    }

    /// The application's own commands, unchanged — and the one thing the
    /// session watches for in the answer: a refusal or a pass saying the
    /// server stopped accepting this device, or an upload order answered
    /// 401 by the shell's mover.
    async fn delegate(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        let Held::Open(application) = &mut self.held else {
            return (refused(lost()), Vec::new());
        };
        let (reply, mut events) =
            application.dispatch(command_id, command).await;
        let answered_signed_out = application.take_signed_out_by_an_answer();
        if says_signed_out(&reply)
            || ended_signed_out(&events)
            || answered_signed_out
        {
            events.extend(self.the_server_signed_this_device_out().await);
        }
        (reply, events)
    }

    /// A command the application parks on its call, and nothing else: a
    /// refusal whose failure says the server stopped accepting this
    /// device is acted on when the reply comes ([`Session::arrived`]).
    async fn delegate_parked(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Answering, Vec<CoreEvent>) {
        let Held::Open(application) = &mut self.held else {
            return (Answering::now(refused(lost())), Vec::new());
        };
        application.serve(command_id, command).await
    }

    /// Every call something waits on, by ticket; none while no account
    /// is open. A binding holding a call of another ticket holds a
    /// cancelled one's, and drops it.
    pub fn calls_in_flight(&self) -> Vec<u64> {
        match &self.held {
            Held::Open(application) => application.calls_in_flight(),
            _ => Vec::new(),
        }
    }

    /// A call's answer: the step or the reply of what waits on it, and
    /// what it raised. An answer nothing waits on — its pass cancelled,
    /// its account signed out — writes nothing and raises nothing.
    ///
    /// **A step that ends signed out is a refused command**, and so is a
    /// parked command's reply saying so: each does here what
    /// [`Session::delegate`] does after one — the token entry goes and
    /// the phase moves.
    pub async fn arrived(&mut self, arrival: Arrival) -> Vec<CoreEvent> {
        let Held::Open(application) = &mut self.held else {
            return Vec::new();
        };
        let mut events = application.arrived(arrival);
        let answered = application.take_answers();
        let told_signed_out =
            answered.iter().any(|(_, reply)| says_signed_out(reply));
        self.answers.extend(answered);
        if ended_signed_out(&events) || told_signed_out {
            events.extend(self.the_server_signed_this_device_out().await);
        }
        events
    }

    /// A call that ended without resolving, by its ticket: what waited on
    /// it ends refused ([`Application::call_lost`]). Nothing while no
    /// account is open, as for an answer nothing waits on.
    pub fn call_lost(&mut self, ticket: u64) -> Vec<CoreEvent> {
        match &mut self.held {
            Held::Open(application) => application.call_lost(ticket),
            _ => Vec::new(),
        }
    }

    /// The replies of parked commands whose calls came back, or which the
    /// account closing under them refused, by the id
    /// [`Answering::Later`] named, once each.
    pub fn take_answers(&mut self) -> Vec<(u64, Reply)> {
        if let Held::Open(application) = &mut self.held {
            self.answers.extend(application.take_answers());
        }
        mem::take(&mut self.answers)
    }

    fn take_answer(&mut self, parked: u64) -> Option<Reply> {
        if let Held::Open(application) = &mut self.held {
            self.answers.extend(application.take_answers());
        }
        let at = self.answers.iter().position(|(id, _)| *id == parked)?;
        Some(self.answers.remove(at).1)
    }

    /// The server refuses this device's token.
    ///
    /// **The token entry alone goes.** The keyring and every record stay
    /// where they are: the unsynced work on this device exists nowhere
    /// else, and the keyring is the only thing that reads it. The
    /// session does this itself rather than waiting to be told to, so a
    /// refused call, a pass that ended signed out and an open whose
    /// first sync did all reach the same place.
    ///
    /// **It always lands**, because the server's answer is final and an
    /// account left open would show a stopped sync as a working one. A
    /// keychain that refuses the removal leaves the token behind, and
    /// the next `Open` over it drops again: from the engine's record
    /// when a pass met the refusal, from the server's 401 when an
    /// account call did — which an `Open` made offline does not reach,
    /// and that one opens the account. A seal the store refuses is gone
    /// past ([`Session::dropped`]).
    async fn the_server_signed_this_device_out(&mut self) -> Vec<CoreEvent> {
        // Refused or not, the drop goes on: what stays is a token the
        // server no longer honours, which the next drop removes.
        let _ = self.secrets.remove(DEVICE_TOKEN_ENTRY).await;
        let mut events = self.dropped();
        events.extend(self.moved_to(left_by_the_servers_drop()));
        events
    }

    /// The open account let go of for the server's drop, asked by no
    /// one, and the passes it was holding ended.
    ///
    /// **A seal the store refuses does not keep the account open**, as
    /// it does for a sign-out the person asked for: it only leaves its
    /// edit due on its cadence, in records the drop keeps, and a
    /// signed-out device sends nothing until it joins again. Every editor
    /// is closed even so. A session already holding the lifecycle has
    /// nothing to let go of.
    fn dropped(&mut self) -> Vec<CoreEvent> {
        let (held, cancelled) = match mem::replace(&mut self.held, Held::Moving)
        {
            Held::Open(mut application) => {
                let _ = application.close_every_editor();
                let (enrolment, cancelled) = self.let_go(*application);
                (Held::Closed(enrolment), cancelled)
            }
            other => (other, Vec::new()),
        };
        self.held = held;
        cancelled
    }

    /// The lifecycle, whatever the session was holding: the open account
    /// is closed and its database handed to a fresh [`Enrolment`] over
    /// the same ports.
    ///
    /// **Every editor session is closed first, through the same call a
    /// `Start` makes.** Closing a note is what brings the edit it owes
    /// due; a session merely dropped leaves that edit sitting past every
    /// pass, which on the revocation path — where the records stay —
    /// would be work this device goes on holding and never sends. A
    /// close that fails hands the account back, still open, rather than
    /// giving the database up; every editor is closed even so, the one
    /// whose seal failed sending its edit on its cadence, and the next
    /// sign-out goes through.
    fn closed(&mut self) -> Result<Enrolment<H, S>, Failure> {
        self.closing().map(|(enrolment, _)| enrolment)
    }

    /// [`Session::closed`], and the end of the passes the account was
    /// holding in flight and of the commands parked on a call, each
    /// answered [`Failure::NoAccount`].
    ///
    /// **The passes are cancelled only once the editors have closed**, so
    /// a close that fails — and the refused command it answers — leaves
    /// them in flight and raises nothing. The server's drop goes on past
    /// a refused close ([`Session::dropped`]).
    fn closing(
        &mut self,
    ) -> Result<(Enrolment<H, S>, Vec<CoreEvent>), Failure> {
        match mem::replace(&mut self.held, Held::Moving) {
            Held::Closed(enrolment) => Ok((enrolment, Vec::new())),
            Held::Open(mut application) => {
                if let Err(error) = application.close_every_editor() {
                    self.held = Held::Open(application);
                    return Err(super::refusal(error));
                }
                Ok(self.let_go(*application))
            }
            Held::Moving => Err(lost()),
        }
    }

    /// The account let go of, its editors already closed: its passes
    /// and its picture orders cancelled, the orders' files removed, its
    /// parked commands refused, and its database handed to a lifecycle
    /// over the same ports.
    ///
    /// The cancel comes before the account is let go of, so it is ahead
    /// of any clearing (`B033`) and a call that outlives the account
    /// answers into nothing. **Nothing here can fail**: the lifecycle is
    /// built over the database without migrating it, which the engine
    /// did on the same handle, so the session is never left holding
    /// nothing.
    fn let_go(
        &mut self,
        mut application: Application<H, C>,
    ) -> (Enrolment<H, S>, Vec<CoreEvent>) {
        let mut cancelled = application.cancel_transfer();
        cancelled.extend(application.cancel_record());
        cancelled.extend(application.let_go_of_orders());
        application.refuse_parked(&Failure::NoAccount);
        self.answers.extend(application.take_answers());
        let storage = application.into_account().close();
        (self.lifecycle_over(storage), cancelled)
    }
}

impl<S, H, C> Session<S, H, C>
where
    S: SecureStore + Clone,
    H: Http + Clone + 'static,
    C: Clock + Clone + 'static,
{
    /// The next call the open account is waiting to send, once
    /// ([`Application::take_call`]). A binding asks after every command
    /// and every answer it hands back, until this answers none.
    pub fn take_call(&mut self) -> Option<Call> {
        match &mut self.held {
            Held::Open(application) => application.take_call(),
            _ => None,
        }
    }

    /// The call a parked command waits on, for [`Session::dispatch`],
    /// which drives that command's calls and no one else's.
    fn take_call_for(&mut self, parked: u64) -> Option<Call> {
        match &mut self.held {
            Held::Open(application) => application.take_parked_call(parked),
            _ => None,
        }
    }
}

/// Which phase a device holding these adds up to, and why it has no
/// account when it has none.
///
/// A database bound to an account and its keyring, with no token, is
/// what the server's drop leaves, and the cause is read off that state
/// wherever it is found: a restart finds the one the drop announced. A
/// join cut off between binding the database and writing the token
/// leaves the same state and reads the same; a sign-out removes all
/// three and a fresh install has none, so neither carries a cause.
fn phase_holding(bound: bool, keyring: bool, token: bool) -> Phase {
    if bound && keyring && token {
        return Phase::Enrolled;
    }
    let cause = (bound && keyring).then_some(NoAccountCause::SignedOut);
    Phase::NoAccount { cause }
}

/// The server's drop removes the token alone, from an account that was
/// open and so bound and holding its keyring.
fn left_by_the_servers_drop() -> Phase {
    phase_holding(true, true, false)
}

/// Whether the answer says the server has stopped accepting this
/// device: a refusal on a call that carried the token, or the exit flush
/// ending there. A pass ends in an event ([`ended_signed_out`]), and an
/// open's first sync is read off its bootstrap ([`Session::open`]).
fn says_signed_out(reply: &Reply) -> bool {
    matches!(
        reply,
        Reply::Refused {
            failure: Failure::SignedOut
        } | Reply::PassFinished {
            outcome: super::PassOutcome::SignedOut
        }
    )
}

/// Whether a pass ended signed out among these events.
///
/// **Both passes, because both carry the token.** Each answers
/// `Accepted` and ends in a [`CoreEvent::PassFinished`], and a device
/// the server has stopped accepting would otherwise go on asking with a
/// token nothing honours.
fn ended_signed_out(events: &[CoreEvent]) -> bool {
    events.iter().any(|event| {
        matches!(
            event,
            CoreEvent::PassFinished {
                ended: PassEnded::Record {
                    outcome: super::PassOutcome::SignedOut
                } | PassEnded::Transfer {
                    transfer: super::Transfer {
                        outcome: super::PassOutcome::SignedOut,
                        ..
                    }
                } | PassEnded::Refused {
                    failure: Failure::SignedOut
                },
                ..
            }
        )
    })
}

/// What the server said about itself, with the verdict derived here.
///
/// The floor is compared against the generation this build speaks, in
/// this one place: the authenticated calls derive the same verdict from
/// the same constant, and two surfaces deriving it apart is how they
/// come to disagree.
fn described(info: &crate::ServerInfo) -> ServerDescription {
    let mine = keepclone_sync::wire::API_VERSION;
    ServerDescription {
        registration_open: info.registration_open,
        api_version: info.api_version,
        min_api_version: info.min_api_version,
        this_app_api_version: mine,
        too_old: info.min_api_version > mine,
    }
}

/// The verdict is on the completed address when the text completes, so
/// a bare name reads as the `https://` address the screen will show.
fn address_verdict(typed: &str) -> Reply {
    let completed_address = completion_of(typed);
    let read = completed_address.as_deref().unwrap_or(typed);
    Reply::AddressVerdict {
        verdict: verdict_on(read),
        completed_address,
    }
}

fn refused(failure: Failure) -> Reply {
    Reply::Refused { failure }
}

/// The session is not holding what the command needs: a defect, since
/// every transition puts what it took back, refused or not. Not a state
/// a shell branches on, and the message is what a bug report needs.
fn lost() -> Failure {
    Failure::Internal {
        message: "the session is holding no database".to_owned(),
    }
}

/// The platform's own message, and never a value the core asked the
/// store to keep: the two states a person can act on get a variant each
/// rather than falling into `Internal`, which a shell does not branch
/// on.
fn store_refusal(error: SecureStoreError) -> Failure {
    match error {
        SecureStoreError::Unavailable(message) => {
            Failure::SecureStoreUnavailable { message }
        }
        SecureStoreError::Refused(message) => {
            Failure::SecureStoreRefused { message }
        }
    }
}

/// The lifecycle's error as the refusal a shell acts on.
///
/// Every state a person can be told about has a variant of its own; what
/// is left is a defect, and carries a message rather than a name a shell
/// would have to branch on. No arm interpolates a secret — the closest,
/// `Refused`, carries what the *server* said.
fn enrolment_refusal(error: EnrolmentError) -> Failure {
    match error {
        EnrolmentError::Unreachable => Failure::Offline,
        EnrolmentError::ServerUnavailable { status } => {
            Failure::ServerUnavailable { status }
        }
        EnrolmentError::UpgradeRequired { min_api_version } => {
            Failure::UpgradeRequired { min_api_version }
        }
        EnrolmentError::NotAKeepcloneServer => Failure::NotAKeepcloneServer,
        EnrolmentError::PlainHttpNotConfirmed => Failure::PlainHttpNotConfirmed,
        EnrolmentError::RegistrationClosed => Failure::RegistrationClosed,
        EnrolmentError::InvalidApiKey => Failure::InvalidApiKey,
        EnrolmentError::SignedOut => Failure::SignedOut,
        EnrolmentError::SecretRequired => Failure::SecretRequired,
        EnrolmentError::WrongSecret => Failure::WrongSecret,
        EnrolmentError::KeysSetByAnotherDevice => {
            Failure::KeysSetByAnotherDevice
        }
        EnrolmentError::AccountHasRecords => Failure::AccountHasRecords,
        EnrolmentError::KeyringNotHeld => Failure::KeyringNotHeld,
        EnrolmentError::NotEnrolled => Failure::NoAccount,
        EnrolmentError::KeysUnusable => Failure::KeysUnusable,
        EnrolmentError::Refused { status, error } => {
            Failure::ServerRefused { status, error }
        }
        EnrolmentError::SecureStore(error) => store_refusal(error),
        other => Failure::Internal {
            message: other.to_string(),
        },
    }
}
