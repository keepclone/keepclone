//! The server's sync wire in memory, for the engine's tests.
//!
//! It keeps what the backend keeps and answers as it answers: contiguous
//! `seq`s, idempotency by change id, per-record refusals, a checkpoint
//! that deletes its record's deltas up to the position it names and
//! keeps the three newest checkpoints, reads that return a record's
//! newest checkpoint and the deltas still stored, tombstones, and an
//! account ceiling charged net of that compaction. Faults are switches a
//! test turns on and off.
//!
//! A checkpoint whose position is below the record's newest stored
//! checkpoint is refused `pulled_through_seq_behind_checkpoint`: stored,
//! it would become the newest and hide what that one held.
//!
//! A push for a record the log holds a tombstone for is refused
//! `record_deleted` on every row, after the shape and before the position
//! and the room, as the backend orders it.
//!
//! A record's `DELETE` names `applied_seq`, and is answered as the
//! backend answers it: 400 `applied_seq_invalid` without a number of at
//! least 0; 409 `record_changed`, dropping nothing, while the record holds
//! a live row above it; otherwise the live rows go, counted, and a
//! tombstone replaces any older one at the next seq — and a record with
//! no live row left, a retry among them, answers 0 and spends no seq. Its
//! answer can be lost after it is carried out, and the next one can be
//! refused 400 whatever it names. A purge can be made to land
//! just before the next push is answered: another device deleting the
//! note between this device's pull and its push. The tombstones can be
//! collected, as the backend's maintenance collects them once every
//! device still on the account has pulled past them: nothing of the id
//! is left, and a push under it is stored as a new record. A pull can be
//! answered without moving the cursor, the rail a client stops on.
//!
//! The blob store is the same three calls the backend answers: a `PUT`
//! to the address the client names, refused when the bytes hash to
//! something else, 201 the first time and 200 for a repeat; a `GET` of
//! those bytes back; and a `DELETE` that answers 204 whatever it finds
//! and leaves a marker holding no bytes — or, when a test asks, answers
//! every delete with another status and deletes nothing. A deleted
//! address is 410 on both a download and an upload. Its uploads alone
//! can be made to fail
//! — a status, no route, or a body lost after the headers — while every
//! other call is answered: a proxy that fails a large `PUT` and serves a
//! `GET`. A proxy with a body limit of its own can stand in front of the
//! uploads: one past its limit is answered 413 with the proxy's page,
//! never the server's JSON, and the account never sees it.
//!
//! It never reads a blob. The only thing it computes over the bytes is
//! the digest that checks the address they were sent to, exactly as the
//! backend does (ADR-0001, ADR-0014) — through the crypto crate's own
//! `address`, since a second SHA-256 here would only be a dependency
//! that proves the same arithmetic twice.
//!
//! A checkpoint saying `cuts_history` is kept as its record's only one,
//! which is the whole of what the flag does here; on a delta the flag is
//! refused `cuts_history_unexpected`, and only when it is true, since
//! absent and false say the same thing. The flag is stored nowhere and no
//! read answers it.
//!
//! The log has an identity, created on the first sync call, and a pull
//! answers it as `log_id`. Every sync call is checked first, as the backend
//! checks it (ADR-0045): one naming another identity in `Keepclone-Log-Id`
//! is refused 409 `log_restarted` with the current one; one naming a
//! position above the log's end — `Keepclone-Log-Seen`, a pull's cursor, a
//! checkpoint's `pulled_through_seq`, a delete's `applied_seq` — with the
//! current identity or none is refused the same way under a new identity.
//! Nothing of a refused call is carried out. The log can be backed up and
//! restored from that backup, rows, end and identity together: a server
//! restored from an older backup. The pictures are left as they are.

use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::rc::Rc;

use keepclone_crypto::blob_envelope::address as digest_of;
use keepclone_sync::{Http, Method, Request, Response, Unreachable};
use serde_json::{Value, json};

const CHECKPOINTS_KEPT: usize = 3;

/// A push for a record the account holds a tombstone for.
const RECORD_DELETED: &str = "record_deleted";

/// A refusal about the record rather than one row of it, so every row
/// carries it: no row is at fault.
fn names_every_row(reason: &str) -> bool {
    reason == "account_full" || reason == RECORD_DELETED
}

/// One blob's address hangs off this, as `wire::BLOBS_PATH` builds it.
const BLOBS: &str = "/attachment/blobs/";

/// What the account holds at one address.
#[derive(Clone, Debug, PartialEq, Eq)]
enum Blob {
    Stored(Vec<u8>),
    /// A device deleted it, or deleted an address never stored: a marker
    /// holding no bytes and counting nothing.
    Deleted,
}

#[derive(Clone, Debug)]
pub struct StoredRow {
    pub seq: i64,
    pub record_id: String,
    pub content_json: Option<String>,
    pub deleted: bool,
    pub client_change_id: String,
    pub kind: Option<String>,
}

impl StoredRow {
    fn is_checkpoint(&self) -> bool {
        self.kind.as_deref() == Some("checkpoint")
    }

    fn is_delta(&self) -> bool {
        self.kind.as_deref() == Some("delta")
    }

    fn bytes(&self) -> i64 {
        self.content_json.as_ref().map_or(0, |c| c.len() as i64)
    }
}

#[derive(Default)]
struct State {
    log: Vec<StoredRow>,
    last_seq: i64,
    page_size: usize,
    limit_bytes: Option<i64>,
    unreachable: bool,
    /// How many more pulls are answered before the server goes
    /// unreachable; `None` for no limit.
    pulls_left: Option<usize>,
    status: Option<u16>,
    push_status: Option<u16>,
    storage_read_status: Option<u16>,
    /// Every blob `DELETE` is answered with this, and deletes nothing.
    blob_delete_status: Option<u16>,
    lose_next_push_answer: bool,
    /// The next record delete is carried out and its answer never
    /// arrives.
    lose_next_record_delete_answer: bool,
    /// The next record delete is refused 400 `applied_seq_invalid`, as
    /// the backend refuses one that names no number of at least 0, and
    /// carries out nothing.
    refuse_next_record_delete_as_invalid: bool,
    /// A record another device deletes for good just before the next
    /// push is answered.
    purge_before_next_push: Option<String>,
    /// The next pull answers its page with the cursor it was sent.
    next_pull_stays: bool,
    refused_records: HashMap<String, String>,
    requests: Vec<(Method, String)>,
    /// Every blob upload received, whole: headers and body as sent.
    uploads: Vec<Request>,
    refusals: Vec<String>,
    account: Account,
    blobs: BTreeMap<String, Blob>,
    /// The per-blob ceiling, as `blob_too_large` is enforced and as
    /// `/server/info` publishes it: one number, as on the server.
    max_blob_bytes: usize,
    /// `/server/info` names no `max_blob_bytes`: a server from before
    /// it published one.
    info_names_no_max_blob_bytes: bool,
    /// `/server/info` answers this status instead.
    server_info_status: Option<u16>,
    /// `/server/info` answers 200 with this body instead: what a proxy
    /// or a captive portal in front of the server says.
    server_info_body: Option<Value>,
    /// The raw body of the blob upload being answered. The sync calls
    /// are JSON and this one is not, so it is carried beside them
    /// rather than parsed with them.
    uploaded: Option<Vec<u8>>,
    /// Run on every blob call: a test's clock moved on, as a picture on
    /// a slow link spends the pass's time. A hook rather than a clock,
    /// because the facade's tests share this file and not the clock.
    on_blob_call: Option<Box<dyn Fn()>>,
    /// Addresses whose download answers its headers and never its body.
    stalled_blobs: BTreeSet<String>,
    /// Run on every stalled download: the time the stall cost.
    on_stall: Option<Box<dyn Fn()>>,
    /// What every blob upload meets instead of an answer; nothing is
    /// stored.
    upload_fault: Option<UploadFault>,
    /// A reverse proxy in front of the blob uploads.
    proxy: Option<Proxy>,
    /// The log's identity; `None` until a sync call needs it.
    log_id: Option<String>,
    /// How many identities this server has given its log, for the next
    /// one's name.
    logs_named: usize,
    /// How many sync calls were refused `log_restarted`.
    log_restarted_answers: usize,
}

/// The log as a backup holds it: its rows, its end and its identity.
#[derive(Clone)]
pub struct Backup {
    log: Vec<StoredRow>,
    last_seq: i64,
    log_id: Option<String>,
}

/// How a blob upload fails while [`FakeServer::fail_blob_uploads`] says
/// so.
#[derive(Clone, Copy, Debug)]
pub enum UploadFault {
    /// Answered with this status: a 5xx, a 429, a 401, a 426.
    Status(u16),
    /// Answered with this status and exactly this body: a redirect, a
    /// 410, the server's own 413 or a proxy's, a 200 for bytes it holds.
    Answered { status: u16, body: &'static [u8] },
    /// No connection made: nothing reached the server.
    NotConnected,
    /// No route: unreachable before the headers.
    Unreachable,
    /// The status came and the body did not.
    BodyLost,
}

/// A reverse proxy whose upload limit is below the server's cap. An
/// upload whose body is past `body_limit` is answered 413 with `page`,
/// and the account never sees it; any other passes through.
#[derive(Clone, Debug)]
pub struct Proxy {
    pub body_limit: usize,
    /// The proxy's own body for its 413: an HTML page, nothing, or JSON
    /// naming a code that is not the server's.
    pub page: Vec<u8>,
}

impl Proxy {
    /// A proxy answering as nginx does past `client_max_body_size`.
    pub fn answering_html(body_limit: usize) -> Self {
        let page = "<html><head><title>413 Request Entity Too Large</title>\
                    </head><body><center><h1>413 Request Entity Too Large\
                    </h1></center></body></html>";
        Self {
            body_limit,
            page: page.as_bytes().to_vec(),
        }
    }
}

/// The account behind the log: who may reach it, and the one key
/// material row it holds. The server reads none of it.
#[derive(Default)]
struct Account {
    id: String,
    registration_open: bool,
    api_keys: Vec<(String, String)>,
    devices: Vec<DeviceRow>,
    material: Option<String>,
    /// The material a losing adoption finds stored. Set by a test to
    /// stage the race another device won.
    material_after_adoption: Option<String>,
    /// The next adoption is stored and answered as though it had not
    /// been: a device whose upload landed and whose answer was lost.
    lose_next_adoption_answer: bool,
    revoked_tokens: Vec<String>,
    /// The device id the device list flags `current`, whoever asks: a
    /// server that answers the flag wrongly. `None` flags the caller.
    flagged_current: Option<String>,
}

#[derive(Clone)]
struct DeviceRow {
    id: String,
    device_id: String,
    token: String,
}

/// One account's log, shared by every device a test gives a clone to.
#[derive(Clone)]
pub struct FakeServer(Rc<RefCell<State>>);

impl FakeServer {
    pub fn new() -> Self {
        let state = State {
            page_size: 100,
            max_blob_bytes: 10 * 1024 * 1024,
            account: Account {
                id: "00000000-0000-4000-8000-00000000acc7".to_owned(),
                registration_open: true,
                ..Account::default()
            },
            ..State::default()
        };
        Self(Rc::new(RefCell::new(state)))
    }

    /// Whether `POST /accounts` is answered or refused.
    pub fn set_registration_open(&self, open: bool) {
        self.0.borrow_mut().account.registration_open = open;
    }

    /// An API key this server already knows, as one handed to a user.
    pub fn mint_api_key(&self) -> String {
        self.0.borrow_mut().account.mint_key().1
    }

    /// The key material the account holds, as some device wrote it.
    pub fn material(&self) -> Option<String> {
        self.0.borrow().account.material.clone()
    }

    pub fn set_material(&self, material_json: &str) {
        self.0.borrow_mut().account.material = Some(material_json.to_owned());
    }

    /// The account's key material is gone and its records are not: a
    /// backup an operator restored without that one row.
    pub fn forget_material(&self) {
        self.0.borrow_mut().account.material = None;
    }

    /// The next adoption is refused, and `material_json` is what the
    /// device finds stored: the race another device won.
    pub fn let_another_device_adopt_with(&self, material_json: &str) {
        self.0.borrow_mut().account.material_after_adoption =
            Some(material_json.to_owned());
    }

    /// The next adoption is stored and refused all the same: the answer
    /// to an upload that landed never reached its device.
    pub fn lose_next_adoption_answer(&self) {
        self.0.borrow_mut().account.lose_next_adoption_answer = true;
    }

    /// Every device token, in the order the account enrolled them.
    pub fn device_tokens(&self) -> Vec<String> {
        self.0
            .borrow()
            .account
            .devices
            .iter()
            .map(|device| device.token.clone())
            .collect()
    }

    /// The ids this account's devices call themselves by.
    pub fn enrolled_device_ids(&self) -> Vec<String> {
        self.0
            .borrow()
            .account
            .devices
            .iter()
            .map(|device| device.device_id.clone())
            .collect()
    }

    /// The device list flags the device enrolled as `device_id` as the
    /// one asking, and no other, whichever device asks: a server that
    /// answers `current` wrongly.
    pub fn flag_as_current(&self, device_id: &str) {
        self.0.borrow_mut().account.flagged_current =
            Some(device_id.to_owned());
    }

    /// The server stops accepting `token`, as a revocation does.
    pub fn revoke_token(&self, token: &str) {
        self.0
            .borrow_mut()
            .account
            .revoked_tokens
            .push(token.to_owned());
    }

    /// The bytes the account holds at `address`, `None` for an address
    /// it never stored or a device deleted.
    pub fn blob(&self, address: &str) -> Option<Vec<u8>> {
        match self.0.borrow().blobs.get(address) {
            Some(Blob::Stored(bytes)) => Some(bytes.clone()),
            _ => None,
        }
    }

    /// Whether a device's delete left its marker at `address`.
    pub fn blob_is_deleted(&self, address: &str) -> bool {
        self.0.borrow().blobs.get(address) == Some(&Blob::Deleted)
    }

    /// Every address the account holds bytes at, in order.
    pub fn stored_blobs(&self) -> Vec<String> {
        self.0
            .borrow()
            .blobs
            .iter()
            .filter(|(_, blob)| matches!(blob, Blob::Stored(_)))
            .map(|(address, _)| address.clone())
            .collect()
    }

    /// Stores bytes as another device's upload would.
    pub fn store_blob(&self, bytes: &[u8]) -> String {
        let address = digest_of(bytes);
        self.0
            .borrow_mut()
            .blobs
            .insert(address.clone(), Blob::Stored(bytes.to_vec()));
        address
    }

    /// Bytes at an address they do not hash to: a store that answered
    /// wrongly, and what no client may keep.
    pub fn store_blob_at(&self, address: &str, bytes: &[u8]) {
        self.0
            .borrow_mut()
            .blobs
            .insert(address.to_owned(), Blob::Stored(bytes.to_vec()));
    }

    /// A device deleted the address: it is refused from now on.
    pub fn delete_blob(&self, address: &str) {
        self.0
            .borrow_mut()
            .blobs
            .insert(address.to_owned(), Blob::Deleted);
    }

    /// The ceiling one blob is refused past, as `blob_too_large`.
    pub fn set_max_blob_bytes(&self, bytes: usize) {
        self.0.borrow_mut().max_blob_bytes = bytes;
    }

    /// `/server/info` stops naming the per-blob ceiling, and goes on
    /// enforcing it.
    pub fn stop_publishing_max_blob_bytes(&self) {
        self.0.borrow_mut().info_names_no_max_blob_bytes = true;
    }

    /// `/server/info` answers `status` instead, until `None`.
    pub fn answer_server_info_with(&self, status: Option<u16>) {
        self.0.borrow_mut().server_info_status = status;
    }

    /// `/server/info` answers 200 with `body` instead, until `None`.
    pub fn answer_server_info_with_body(&self, body: Option<Value>) {
        self.0.borrow_mut().server_info_body = body;
    }

    /// How many times `/server/info` was asked.
    pub fn server_info_reads(&self) -> usize {
        self.count(Method::Get, "/server/info")
    }

    /// Every blob call this account received, in order.
    pub fn blob_requests(&self) -> Vec<(Method, String)> {
        self.requests()
            .into_iter()
            .filter(|(_, path)| path.starts_with("/attachment/blobs/"))
            .collect()
    }

    /// Every blob call from now on runs `hook` before it is answered.
    pub fn on_each_blob_call(&self, hook: impl Fn() + 'static) {
        self.0.borrow_mut().on_blob_call = Some(Box::new(hook));
    }

    /// A download of `address` gets its status and headers, and its body
    /// stalls until [`FakeServer::unstall_blobs`].
    pub fn stall_body_of(&self, address: &str) {
        self.0.borrow_mut().stalled_blobs.insert(address.to_owned());
    }

    /// Every stalled download from now on runs `hook` before it gives
    /// up: a test's clock moved on by the bound the stall used up.
    pub fn on_each_stall(&self, hook: impl Fn() + 'static) {
        self.0.borrow_mut().on_stall = Some(Box::new(hook));
    }

    pub fn unstall_blobs(&self) {
        self.0.borrow_mut().stalled_blobs.clear();
    }

    /// Every blob upload from now on fails as `fault` says, until `None`,
    /// and stores nothing; every other call is answered as before. The
    /// hook of [`FakeServer::on_each_blob_call`] still runs for it.
    ///
    /// Met before [`FakeServer::set_unreachable`], so the two together
    /// fail an upload with `fault` and every other call with no route.
    pub fn fail_blob_uploads(&self, fault: Option<UploadFault>) {
        self.0.borrow_mut().upload_fault = fault;
    }

    /// Every blob upload from now on goes through `proxy`, until `None`:
    /// the operator raising or removing its limit. Records, downloads and
    /// deletes do not meet it.
    pub fn put_a_proxy_in_front(&self, proxy: Option<Proxy>) {
        self.0.borrow_mut().proxy = proxy;
    }

    pub fn set_page_size(&self, size: usize) {
        self.0.borrow_mut().page_size = size;
    }

    /// No request gets an answer until this is turned off: no connection
    /// is made, as on a device offline.
    pub fn set_unreachable(&self, unreachable: bool) {
        let mut state = self.0.borrow_mut();
        state.unreachable = unreachable;
        state.pulls_left = None;
    }

    /// The next `pulls` pulls are answered, and the one after finds the
    /// server unreachable, as does every request until
    /// `set_unreachable(false)`: a process that ends between two pages.
    pub fn answer_only_the_next_pulls(&self, pulls: usize) {
        self.0.borrow_mut().pulls_left = Some(pulls);
    }

    /// Every request is answered with `status` until `None`.
    pub fn answer_every_request_with(&self, status: Option<u16>) {
        self.0.borrow_mut().status = status;
    }

    /// Every push, and nothing else, is answered with `status` until
    /// `None`.
    pub fn answer_pushes_with(&self, status: Option<u16>) {
        self.0.borrow_mut().push_status = status;
    }

    /// Every read of the account's storage, and nothing else, is
    /// answered with `status` until `None`.
    pub fn answer_storage_reads_with(&self, status: Option<u16>) {
        self.0.borrow_mut().storage_read_status = status;
    }

    /// Every picture's delete, and nothing else, is answered with
    /// `status` until `None`, and deletes nothing.
    pub fn answer_blob_deletes_with(&self, status: Option<u16>) {
        self.0.borrow_mut().blob_delete_status = status;
    }

    /// The next push is stored and its answer never arrives: the status
    /// came and the body did not. Not a 5xx, which says the push was not
    /// stored (`push.rs`).
    pub fn lose_next_push_answer(&self) {
        self.0.borrow_mut().lose_next_push_answer = true;
    }

    /// The next record delete is carried out and its answer never
    /// arrives: the device sends it again.
    pub fn lose_next_record_delete_answer(&self) {
        self.0.borrow_mut().lose_next_record_delete_answer = true;
    }

    /// The next record delete is refused 400 `applied_seq_invalid`, and
    /// nothing of the record goes: an answer this device's own deletes
    /// never earn, which a test needs to say what the device does if one
    /// comes.
    pub fn refuse_next_record_delete_as_invalid(&self) {
        self.0.borrow_mut().refuse_next_record_delete_as_invalid = true;
    }

    /// Another device that has read every row deletes `record_id` for
    /// good, now.
    pub fn purge(&self, record_id: &str) {
        self.0.borrow_mut().purge(record_id);
    }

    /// Another device deletes `record_id` for good between this device's
    /// pull and its push: the purge lands just before the next push is
    /// answered.
    pub fn purge_before_next_push(&self, record_id: &str) {
        self.0.borrow_mut().purge_before_next_push = Some(record_id.to_owned());
    }

    /// Every tombstone the log holds goes, as the backend's maintenance
    /// drops one every device still enrolled has pulled past: a device
    /// signed out meanwhile holds no cursor that keeps it.
    pub fn collect_tombstones(&self) {
        self.0.borrow_mut().log.retain(|row| !row.deleted);
    }

    /// The next pull answers its rows with the cursor it was sent rather
    /// than one past them: the rail a pull stops on.
    pub fn answer_next_pull_without_moving(&self) {
        self.0.borrow_mut().next_pull_stays = true;
    }

    /// Every push of `record_id` is refused with `reason`.
    pub fn refuse_record(&self, record_id: &str, reason: &str) {
        let mut state = self.0.borrow_mut();
        state
            .refused_records
            .insert(record_id.to_owned(), reason.to_owned());
    }

    pub fn stop_refusing(&self) {
        self.0.borrow_mut().refused_records.clear();
    }

    pub fn set_limit_bytes(&self, limit: Option<i64>) {
        self.0.borrow_mut().limit_bytes = limit;
    }

    /// The bytes of the log's rows alone. The account's limit and its
    /// storage figure also count the pictures' bytes, so a limit set to
    /// this on an account holding a picture is already past.
    pub fn total_bytes(&self) -> i64 {
        self.0.borrow().log.iter().map(StoredRow::bytes).sum()
    }

    pub fn log(&self) -> Vec<StoredRow> {
        self.0.borrow().log.clone()
    }

    pub fn rows_of(&self, record_id: &str) -> Vec<StoredRow> {
        self.log()
            .into_iter()
            .filter(|row| row.record_id == record_id)
            .collect()
    }

    /// Stores a row as if another client had pushed it.
    pub fn inject(&self, record_id: &str, kind: &str, content_json: &str) {
        let mut state = self.0.borrow_mut();
        state.last_seq += 1;
        let seq = state.last_seq;
        state.log.push(StoredRow {
            seq,
            record_id: record_id.to_owned(),
            content_json: Some(content_json.to_owned()),
            deleted: false,
            client_change_id: format!("injected-{seq}"),
            kind: Some(kind.to_owned()),
        });
    }

    /// The log loses the row at `seq` and keeps every other: what a
    /// server restored from an older backup, or the purge call naming a
    /// delta no checkpoint covers, does to a row a later one builds on.
    pub fn lose_row(&self, seq: i64) {
        self.0.borrow_mut().log.retain(|row| row.seq != seq);
    }

    /// The log as it stands now, to restore later.
    pub fn back_up(&self) -> Backup {
        let state = self.0.borrow();
        Backup {
            log: state.log.clone(),
            last_seq: state.last_seq,
            log_id: state.log_id.clone(),
        }
    }

    /// The log goes back to `backup`: every row stored since is gone, the
    /// end is the backup's, and so is the identity — the one the devices
    /// that read it already hold.
    pub fn restore(&self, backup: &Backup) {
        let mut state = self.0.borrow_mut();
        state.log = backup.log.clone();
        state.last_seq = backup.last_seq;
        state.log_id = backup.log_id.clone();
    }

    /// The log's identity now, if a sync call has given it one.
    pub fn log_id(&self) -> Option<String> {
        self.0.borrow().log_id.clone()
    }

    /// How many sync calls were refused `log_restarted`.
    pub fn log_restarted_answers(&self) -> usize {
        self.0.borrow().log_restarted_answers
    }

    /// The highest seq the log has handed out.
    pub fn last_seq(&self) -> i64 {
        self.0.borrow().last_seq
    }

    /// Every reason a pushed row was refused with, in order.
    pub fn refusals(&self) -> Vec<String> {
        self.0.borrow().refusals.clone()
    }

    /// Every request received, in order.
    pub fn requests(&self) -> Vec<(Method, String)> {
        self.0.borrow().requests.clone()
    }

    pub fn clear_requests(&self) {
        self.0.borrow_mut().requests.clear();
    }

    /// Every blob upload received, in order, as it was sent: what tells
    /// one sender's request from another's.
    pub fn uploads(&self) -> Vec<Request> {
        self.0.borrow().uploads.clone()
    }

    pub fn pushes(&self) -> usize {
        self.count(Method::Post, "/sync/push")
    }

    pub fn pulls(&self) -> usize {
        self.count(Method::Post, "/sync/pull")
    }

    fn count(&self, method: Method, path: &str) -> usize {
        self.requests()
            .iter()
            .filter(|(m, p)| *m == method && p == path)
            .count()
    }
}

impl Http for FakeServer {
    async fn send(&self, request: Request) -> Result<Response, Unreachable> {
        let path = request
            .url
            .split_once("://")
            .and_then(|(_, rest)| {
                rest.find('/').map(|at| rest[at..].to_owned())
            })
            .unwrap_or_default();
        let mut state = self.0.borrow_mut();
        state.requests.push((request.method, path.clone()));
        if request.method == Method::Put && path.starts_with(BLOBS) {
            state.uploads.push(request.clone());
        }
        if path == "/sync/pull"
            && let Some(left) = state.pulls_left
        {
            state.unreachable = left == 0;
            state.pulls_left = left.checked_sub(1);
        }
        if request.method == Method::Put
            && path.starts_with(BLOBS)
            && let Some(fault) = state.upload_fault
        {
            if let Some(hook) = &state.on_blob_call {
                hook();
            }
            return match fault {
                UploadFault::Status(status) => {
                    Ok(answer(status, json!({"error": "injected"})))
                }
                UploadFault::Answered { status, body } => Ok(Response {
                    status,
                    body: body.to_vec(),
                }),
                UploadFault::NotConnected => Err(Unreachable::NotConnected),
                UploadFault::Unreachable => Err(Unreachable::BeforeHeaders),
                UploadFault::BodyLost => Err(Unreachable::AfterHeaders),
            };
        }
        if state.unreachable {
            return Err(Unreachable::NotConnected);
        }
        if request.method == Method::Put
            && path.starts_with(BLOBS)
            && let Some(proxy) = &state.proxy
            && request.body.len() > proxy.body_limit
        {
            if let Some(hook) = &state.on_blob_call {
                hook();
            }
            let body = proxy.page.clone();
            return Ok(Response { status: 413, body });
        }
        let stalls = path
            .strip_prefix(BLOBS)
            .is_some_and(|address| state.stalled_blobs.contains(address));
        if request.method == Method::Get && stalls {
            if let Some(hook) = &state.on_stall {
                hook();
            }
            return Err(Unreachable::AfterHeaders);
        }
        if let Some(status) = state.status {
            return Ok(answer(status, json!({"error": "injected"})));
        }
        if let Some(status) = state.push_status
            && path == "/sync/push"
        {
            return Ok(answer(status, json!({"error": "injected"})));
        }
        if let Some(status) = state.storage_read_status
            && path == "/account/storage"
        {
            return Ok(answer(status, json!({"error": "injected"})));
        }
        if let Some(status) = state.blob_delete_status
            && request.method == Method::Delete
            && path.starts_with(BLOBS)
        {
            return Ok(answer(status, json!({"error": "injected"})));
        }
        if let Some(status) = state.server_info_status
            && path == "/server/info"
        {
            return Ok(answer(status, json!({"error": "injected"})));
        }
        if let Some(body) = &state.server_info_body
            && path == "/server/info"
        {
            return Ok(answer(200, body.clone()));
        }
        if path.starts_with(BLOBS) {
            state.uploaded = Some(request.body.clone());
            if let Some(hook) = &state.on_blob_call {
                hook();
            }
        }
        let a_record_delete = request.method == Method::Delete
            && path.starts_with("/sync/records/");
        if a_record_delete && state.refuse_next_record_delete_as_invalid {
            state.refuse_next_record_delete_as_invalid = false;
            return Ok(answer(400, json!({"error": "applied_seq_invalid"})));
        }
        let body: Value =
            serde_json::from_slice(&request.body).unwrap_or(Value::Null);
        if path.starts_with("/sync/")
            && let Some(refused) = state.log_check(&request, &path, &body)
        {
            return Ok(refused);
        }
        let bearer = bearer_of(&request);
        let last_seq = state.last_seq;
        let published_max_blob_bytes = (!state.info_names_no_max_blob_bytes)
            .then_some(state.max_blob_bytes);
        let account = &mut state.account;
        let response = match (request.method, path.as_str()) {
            (Method::Get, "/server/info") => {
                account.info(published_max_blob_bytes)
            }
            (Method::Post, "/accounts") => account.create(),
            (Method::Post, "/auth/enrol") => account.enrol(&body),
            (Method::Get, "/account/key-material") => {
                account.authenticated(bearer.as_deref(), Account::read_keys)
            }
            (Method::Post, "/account/key-material") => account
                .authenticated(bearer.as_deref(), |account| {
                    account.adopt(&body, last_seq)
                }),
            (Method::Post, "/account/key-material:restore") => account
                .authenticated(bearer.as_deref(), |account| {
                    account.restore_keys(&body)
                }),
            (Method::Put, "/account/key-material") => account
                .authenticated(bearer.as_deref(), |account| {
                    account.replace_keys(&body)
                }),
            (Method::Get, "/auth/devices") => account
                .authenticated(bearer.as_deref(), |account| {
                    account.list_devices(bearer.as_deref())
                }),
            (Method::Delete, path) if path.starts_with("/auth/devices/") => {
                let row = path["/auth/devices/".len()..].to_owned();
                account.authenticated(bearer.as_deref(), |account| {
                    account.revoke_device(&row)
                })
            }
            (Method::Get, "/auth/keys") => {
                account.authenticated(bearer.as_deref(), Account::list_keys)
            }
            (Method::Post, "/auth/keys") => {
                account.authenticated(bearer.as_deref(), Account::add_key)
            }
            (Method::Delete, path) if path.starts_with("/auth/keys/") => {
                let id = path["/auth/keys/".len()..].to_owned();
                account.authenticated(bearer.as_deref(), |account| {
                    account.revoke_key(&id)
                })
            }
            _ => state.sync_route(request.method, &path, &body),
        };
        if path == "/sync/push" && state.lose_next_push_answer {
            state.lose_next_push_answer = false;
            return Err(Unreachable::AfterHeaders);
        }
        if a_record_delete && state.lose_next_record_delete_answer {
            state.lose_next_record_delete_answer = false;
            return Err(Unreachable::AfterHeaders);
        }
        Ok(response)
    }
}

impl State {
    /// The refusal a sync call meets when it names another log, or a
    /// position above this one's end; none when it may go on. A position
    /// above the end with this log's identity or none gives the log a new
    /// one first (ADR-0045).
    fn log_check(
        &mut self,
        request: &Request,
        path: &str,
        body: &Value,
    ) -> Option<Response> {
        let current = self.current_log_id();
        let claimed = header_of(request, "Keepclone-Log-Id");
        if claimed.is_some_and(|claimed| claimed != current) {
            return Some(self.log_restarted(current));
        }
        let seen = header_of(request, "Keepclone-Log-Seen")
            .and_then(|seen| seen.parse::<i64>().ok())
            .unwrap_or(0);
        let highest = seen.max(position_named(path, body));
        if highest <= self.last_seq {
            return None;
        }
        let renamed = self.name_log();
        Some(self.log_restarted(renamed))
    }

    fn current_log_id(&mut self) -> String {
        match &self.log_id {
            Some(log_id) => log_id.clone(),
            None => self.name_log(),
        }
    }

    fn name_log(&mut self) -> String {
        self.logs_named += 1;
        let log_id = format!("log-{}", self.logs_named);
        self.log_id = Some(log_id.clone());
        log_id
    }

    fn log_restarted(&mut self, log_id: String) -> Response {
        self.log_restarted_answers += 1;
        answer(409, json!({"error": "log_restarted", "log_id": log_id}))
    }

    fn sync_route(
        &mut self,
        method: Method,
        path: &str,
        body: &Value,
    ) -> Response {
        match (method, path) {
            (Method::Post, "/sync/push") => self.push(body),
            (Method::Post, "/sync/pull") => {
                let stays = std::mem::take(&mut self.next_pull_stays);
                self.pull(body, stays)
            }
            (Method::Post, "/sync/records:fetch") => self.fetch(body),
            (Method::Get, "/account/storage") => self.storage(),
            (Method::Delete, path) if path.starts_with("/sync/records/") => {
                self.purge_named(&path["/sync/records/".len()..])
            }
            (method, path) if path.starts_with(BLOBS) => {
                self.blob_route(method, &path[BLOBS.len()..])
            }
            _ => answer(404, json!({"error": "not_found"})),
        }
    }

    /// The account's blob store: upload, download, delete.
    fn blob_route(&mut self, method: Method, address: &str) -> Response {
        match method {
            Method::Put => self.upload_blob(address),
            Method::Get => self.download_blob(address),
            Method::Delete => self.delete_blob(address),
            Method::Post => answer(405, json!({"error": "method_not_allowed"})),
        }
    }

    /// **201 when this call stored the bytes, 200 when the account
    /// already had them**, and nothing written either way for the
    /// second one: a replayed upload after a lost ack.
    ///
    /// The cap is checked before the address, as the backend's read is,
    /// and the address before the account's room — no amount of room
    /// takes bytes that hash to something else.
    fn upload_blob(&mut self, address: &str) -> Response {
        let bytes = self.uploaded.take().unwrap_or_default();
        if bytes.len() > self.max_blob_bytes {
            return answer(413, json!({"error": "blob_too_large"}));
        }
        if digest_of(&bytes) != address {
            return answer(400, json!({"error": "hash_mismatch"}));
        }
        match self.blobs.get(address) {
            Some(Blob::Deleted) => {
                answer(410, json!({"error": "blob_deleted"}))
            }
            Some(Blob::Stored(_)) => answer(
                200,
                json!({"ciphertext_hash": address, "size_bytes": bytes.len()}),
            ),
            None => {
                let size = bytes.len();
                if self.blob_room_is_gone(size) {
                    return answer(507, json!({"error": "account_full"}));
                }
                self.blobs.insert(address.to_owned(), Blob::Stored(bytes));
                answer(
                    201,
                    json!({"ciphertext_hash": address, "size_bytes": size}),
                )
            }
        }
    }

    /// Whether a new blob of `size` would put the account past its
    /// limit. A blob the account holds is never charged, which is why
    /// only this arm asks (ADR-0035).
    fn blob_room_is_gone(&self, size: usize) -> bool {
        let Some(limit) = self.limit_bytes else {
            return false;
        };
        self.stored_total() + size as i64 > limit
    }

    fn stored_total(&self) -> i64 {
        let rows: i64 = self.log.iter().map(StoredRow::bytes).sum();
        let blobs: i64 = self
            .blobs
            .values()
            .map(|blob| match blob {
                Blob::Stored(bytes) => bytes.len() as i64,
                Blob::Deleted => 0,
            })
            .sum();
        rows + blobs
    }

    /// The bytes exactly as they arrived, and never a content type
    /// derived from them: sniffing one would be this server reading
    /// content.
    fn download_blob(&self, address: &str) -> Response {
        match self.blobs.get(address) {
            Some(Blob::Stored(bytes)) => Response {
                status: 200,
                body: bytes.clone(),
            },
            Some(Blob::Deleted) => {
                answer(410, json!({"error": "blob_deleted"}))
            }
            None => answer(404, json!({"error": "blob_not_found"})),
        }
    }

    /// **204 every time**: for a stored blob, for an address already
    /// deleted, and for one never stored, which gets a marker too — the
    /// bytes of a picture removed while its upload was still out are
    /// exactly what must not land there afterwards.
    fn delete_blob(&mut self, address: &str) -> Response {
        self.blobs.insert(address.to_owned(), Blob::Deleted);
        no_content()
    }
}

/// The value of the header `name` on `request`, if it carries one.
fn header_of(request: &Request, name: &str) -> Option<String> {
    request
        .headers
        .iter()
        .find(|(header, _)| header.eq_ignore_ascii_case(name))
        .map(|(_, value)| value.clone())
}

/// The highest position a sync call names in its own right: a pull's
/// cursor, a checkpoint's `pulled_through_seq`, a delete's `applied_seq`.
fn position_named(path: &str, body: &Value) -> i64 {
    if path == "/sync/pull" {
        return body["cursor"]["value"]
            .as_str()
            .and_then(|value| value.parse().ok())
            .unwrap_or(0);
    }
    if path == "/sync/push" {
        return body["snapshots"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|row| row["pulled_through_seq"].as_i64())
            .max()
            .unwrap_or(0);
    }
    path.split_once("?applied_seq=")
        .and_then(|(_, seq)| seq.parse().ok())
        .unwrap_or(0)
}

/// The bearer token a request carries, if it carries one.
fn bearer_of(request: &Request) -> Option<String> {
    request
        .headers
        .iter()
        .find(|(name, _)| name.eq_ignore_ascii_case("authorization"))
        .and_then(|(_, value)| value.strip_prefix("Bearer "))
        .map(str::to_owned)
}

impl Account {
    fn info(&self, max_blob_bytes: Option<usize>) -> Response {
        let mut body = json!({
            "registration_open": self.registration_open,
            "api_version": 1,
            "min_api_version": 1,
            "service": "keepclone",
        });
        if let Some(max_blob_bytes) = max_blob_bytes {
            body["max_blob_bytes"] = json!(max_blob_bytes);
        }
        answer(200, body)
    }

    fn create(&mut self) -> Response {
        if !self.registration_open {
            return answer(403, json!({"error": "registration_closed"}));
        }
        let (_, key) = self.mint_key();
        answer(201, json!({"account_id": self.id, "api_key": key}))
    }

    fn mint_key(&mut self) -> (String, String) {
        let id = format!("key-{}", self.api_keys.len() + 1);
        let key = format!("api-key-{}", self.api_keys.len() + 1);
        self.api_keys.push((id.clone(), key.clone()));
        (id, key)
    }

    /// One row per device id, so a device enrolling again is the device
    /// the account already has rather than a second one.
    fn enrol(&mut self, body: &Value) -> Response {
        let api_key = body["api_key"].as_str().unwrap_or_default();
        if !self.api_keys.iter().any(|(_, key)| key == api_key) {
            return answer(401, json!({"error": "invalid_api_key"}));
        }
        let device_id = body["device_id"].as_str().unwrap_or_default();
        let token = format!("device-token-{}", self.devices.len() + 1);
        let existing = self
            .devices
            .iter_mut()
            .find(|device| device.device_id == device_id);
        let token = match existing {
            Some(device) => {
                device.token = token;
                device.token.clone()
            }
            None => {
                self.devices.push(DeviceRow {
                    id: format!("device-{}", self.devices.len() + 1),
                    device_id: device_id.to_owned(),
                    token: token.clone(),
                });
                token
            }
        };
        answer(
            200,
            json!({
                "token": token,
                "account_id": self.id,
                "device_id": device_id,
            }),
        )
    }

    /// Every call but the three anonymous ones needs a device token.
    fn authenticated(
        &mut self,
        bearer: Option<&str>,
        route: impl FnOnce(&mut Self) -> Response,
    ) -> Response {
        let known = bearer.is_some_and(|token| {
            self.devices.iter().any(|device| device.token == token)
                && !self.revoked_tokens.iter().any(|gone| gone == token)
        });
        if !known {
            return answer(401, json!({"error": "unauthorized"}));
        }
        route(self)
    }

    fn read_keys(&mut self) -> Response {
        match &self.material {
            Some(material) => answer(200, json!({"material_json": material})),
            None => answer(404, json!({"error": "no_key_material"})),
        }
    }

    /// The account's first key material, and only ever its first.
    fn adopt(&mut self, body: &Value, last_seq: i64) -> Response {
        if last_seq > 0 {
            return answer(409, json!({"error": "account_has_records"}));
        }
        if let Some(winner) = self.material_after_adoption.take() {
            self.material = Some(winner);
            return answer(409, json!({"error": "key_material_exists"}));
        }
        if self.material.is_some() {
            return answer(409, json!({"error": "key_material_exists"}));
        }
        self.material = body["material_json"].as_str().map(str::to_owned);
        if self.lose_next_adoption_answer {
            self.lose_next_adoption_answer = false;
            return answer(409, json!({"error": "key_material_exists"}));
        }
        no_content()
    }

    /// A rewrap: one document per account, replaced whole. It creates
    /// nothing, so an account with none answers as a read does.
    fn replace_keys(&mut self, body: &Value) -> Response {
        if self.material.is_none() {
            return answer(404, json!({"error": "no_key_material"}));
        }
        self.material = body["material_json"].as_str().map(str::to_owned);
        no_content()
    }

    /// The account's devices, without their names.
    fn list_devices(&mut self, bearer: Option<&str>) -> Response {
        let rows: Vec<Value> = self
            .devices
            .iter()
            .map(|device| {
                json!({
                    "id": device.id,
                    "device_id": device.device_id,
                    "created_at": "2026-09-20T10:00:00Z",
                    "last_seen_at": "2026-09-20T10:00:00Z",
                    "current": match &self.flagged_current {
                        Some(flagged) => *flagged == device.device_id,
                        None => Some(device.token.as_str()) == bearer,
                    },
                })
            })
            .collect();
        answer(200, Value::Array(rows))
    }

    /// Signs a device out for good, by the row id the list carries.
    fn revoke_device(&mut self, row_id: &str) -> Response {
        let before = self.devices.len();
        self.devices.retain(|device| device.id != row_id);
        match self.devices.len() < before {
            true => no_content(),
            false => answer(404, json!({"error": "not_found"})),
        }
    }

    fn list_keys(&mut self) -> Response {
        let rows: Vec<Value> = self
            .api_keys
            .iter()
            .map(|(id, _)| {
                json!({
                    "id": id,
                    "created_at": "2026-09-20T10:00:00Z",
                    "last_used_at": Value::Null,
                })
            })
            .collect();
        answer(200, Value::Array(rows))
    }

    fn add_key(&mut self) -> Response {
        let (id, key) = self.mint_key();
        answer(201, json!({"id": id, "api_key": key}))
    }

    fn revoke_key(&mut self, id: &str) -> Response {
        let before = self.api_keys.len();
        self.api_keys.retain(|(key_id, _)| key_id != id);
        match self.api_keys.len() < before {
            true => no_content(),
            false => answer(404, json!({"error": "not_found"})),
        }
    }

    /// The repair: the same create-only write, without the guard on an
    /// account that has records.
    fn restore_keys(&mut self, body: &Value) -> Response {
        if self.material.is_some() {
            return answer(409, json!({"error": "key_material_exists"}));
        }
        self.material = body["material_json"].as_str().map(str::to_owned);
        no_content()
    }
}

fn no_content() -> Response {
    Response {
        status: 204,
        body: Vec::new(),
    }
}

fn answer(status: u16, body: Value) -> Response {
    Response {
        status,
        body: serde_json::to_vec(&body).unwrap_or_default(),
    }
}

struct Pushed {
    client_change_id: String,
    record_id: String,
    content_json: String,
    kind: Option<String>,
    pulled_through_seq: Option<i64>,
    cuts_history: bool,
}

impl Pushed {
    fn checkpoints_kept(&self) -> usize {
        if self.cuts_history {
            1
        } else {
            CHECKPOINTS_KEPT
        }
    }
}

impl State {
    fn push(&mut self, body: &Value) -> Response {
        if let Some(record_id) = self.purge_before_next_push.take() {
            self.purge(&record_id);
        }
        let pushed: Vec<Pushed> = body["snapshots"]
            .as_array()
            .map(|rows| rows.iter().map(pushed_from).collect())
            .unwrap_or_default();
        let last_seq_before = self.last_seq;
        let mut groups: BTreeMap<String, Vec<&Pushed>> = BTreeMap::new();
        for row in &pushed {
            groups.entry(row.record_id.clone()).or_default().push(row);
        }
        let mut refused: HashMap<String, (String, String)> = HashMap::new();
        for (record_id, rows) in &groups {
            if let Some(refusal) =
                self.refusal(record_id, rows, last_seq_before)
            {
                refused.insert(record_id.clone(), refusal);
            }
        }
        let mut seq_by = serde_json::Map::new();
        let mut rejected = Vec::new();
        let (mut first, mut last) = (None, None);
        for row in &pushed {
            if let Some((at_fault, reason)) = refused.get(&row.record_id) {
                let reason = if names_every_row(reason)
                    || *at_fault == row.client_change_id
                {
                    reason.as_str()
                } else {
                    "record_group_refused"
                };
                self.refusals.push(reason.to_owned());
                rejected.push(json!({
                    "client_change_id": row.client_change_id,
                    "reason": reason,
                }));
                continue;
            }
            if let Some(existing) = self.seq_of(&row.client_change_id) {
                seq_by.insert(row.client_change_id.clone(), json!(existing));
                continue;
            }
            let seq = self.store(row);
            first.get_or_insert(seq);
            last = Some(seq);
            seq_by.insert(row.client_change_id.clone(), json!(seq));
        }
        answer(
            200,
            json!({
                "seq_by_client_change_id": seq_by,
                "first_seq": first,
                "last_seq": last,
                "rejected": rejected,
            }),
        )
    }

    /// Shape, then the tombstone, then the checkpoint's position, room
    /// last: the backend's order.
    fn refusal(
        &self,
        record_id: &str,
        rows: &[&Pushed],
        last_seq_before: i64,
    ) -> Option<(String, String)> {
        let first = rows.first()?.client_change_id.clone();
        if let Some(reason) = self.refused_records.get(record_id) {
            return Some((first, reason.clone()));
        }
        let shape = |row: &Pushed| {
            shape_fault(row, last_seq_before).or_else(|| cut_fault(row))
        };
        if let Some(fault) = self.first_fault(rows, shape) {
            return Some(fault);
        }
        if self.holds_tombstone(record_id) {
            return Some((first, RECORD_DELETED.to_owned()));
        }
        let newest = self.newest_checkpoint(record_id).unwrap_or(0);
        let behind = |row: &Pushed| behind_fault(row, newest);
        if let Some(fault) = self.first_fault(rows, behind) {
            return Some(fault);
        }
        let limit = self.limit_bytes?;
        let growth = self.growth(record_id, rows);
        let total: i64 = self.stored_total();
        (growth > 0 && total + growth > limit)
            .then(|| (first, "account_full".to_owned()))
    }

    /// The first row not stored yet that `fault` finds wrong, under its
    /// reason: a replay is answered as it stands.
    fn first_fault(
        &self,
        rows: &[&Pushed],
        fault: impl Fn(&Pushed) -> Option<&'static str>,
    ) -> Option<(String, String)> {
        rows.iter()
            .filter(|row| self.seq_of(&row.client_change_id).is_none())
            .find_map(|row| {
                let reason = fault(row)?;
                Some((row.client_change_id.clone(), reason.to_owned()))
            })
    }

    /// Whether the account deleted the record: the backend's check,
    /// which reads the tombstone and nothing of the push.
    fn holds_tombstone(&self, record_id: &str) -> bool {
        self.log
            .iter()
            .any(|row| row.record_id == record_id && row.deleted)
    }

    /// What storing `rows` and the compaction they trigger adds to the
    /// record's bytes.
    fn growth(&self, record_id: &str, rows: &[&Pushed]) -> i64 {
        let mut simulated = self.clone_without_limit();
        let before: i64 = simulated.bytes_of(record_id);
        for row in rows {
            if simulated.seq_of(&row.client_change_id).is_none() {
                simulated.store(row);
            }
        }
        simulated.bytes_of(record_id) - before
    }

    fn clone_without_limit(&self) -> State {
        State {
            log: self.log.clone(),
            last_seq: self.last_seq,
            page_size: self.page_size,
            ..State::default()
        }
    }

    fn bytes_of(&self, record_id: &str) -> i64 {
        self.log
            .iter()
            .filter(|row| row.record_id == record_id)
            .map(StoredRow::bytes)
            .sum()
    }

    fn seq_of(&self, client_change_id: &str) -> Option<i64> {
        self.log
            .iter()
            .find(|row| row.client_change_id == client_change_id)
            .map(|row| row.seq)
    }

    fn store(&mut self, row: &Pushed) -> i64 {
        self.last_seq += 1;
        let seq = self.last_seq;
        self.log.push(StoredRow {
            seq,
            record_id: row.record_id.clone(),
            content_json: Some(row.content_json.clone()),
            deleted: false,
            client_change_id: row.client_change_id.clone(),
            kind: row.kind.clone(),
        });
        if let Some(position) = row.pulled_through_seq {
            self.compact(&row.record_id, position, row.checkpoints_kept());
        }
        seq
    }

    /// The record's deltas up to `position` go, and every checkpoint but
    /// the newest `checkpoints_kept` — one for a checkpoint that cuts.
    fn compact(
        &mut self,
        record_id: &str,
        position: i64,
        checkpoints_kept: usize,
    ) {
        self.log.retain(|row| {
            !(row.record_id == record_id
                && row.is_delta()
                && row.seq <= position)
        });
        let mut checkpoints: Vec<i64> = self
            .log
            .iter()
            .filter(|row| row.record_id == record_id && row.is_checkpoint())
            .map(|row| row.seq)
            .collect();
        checkpoints.sort_unstable_by(|a, b| b.cmp(a));
        let kept: Vec<i64> =
            checkpoints.into_iter().take(checkpoints_kept).collect();
        self.log.retain(|row| {
            !(row.record_id == record_id
                && row.is_checkpoint()
                && !kept.contains(&row.seq))
        });
    }

    fn newest_checkpoint(&self, record_id: &str) -> Option<i64> {
        self.log
            .iter()
            .filter(|row| row.record_id == record_id && row.is_checkpoint())
            .map(|row| row.seq)
            .max()
    }

    /// A read leaves out every checkpoint but the record's newest.
    fn readable(&self, row: &StoredRow) -> bool {
        !row.is_checkpoint()
            || self.newest_checkpoint(&row.record_id) == Some(row.seq)
    }

    fn pull(&self, body: &Value, stays: bool) -> Response {
        let cursor: i64 = body["cursor"]["value"]
            .as_str()
            .and_then(|value| value.parse().ok())
            .unwrap_or(0);
        let page: Vec<&StoredRow> = self
            .log
            .iter()
            .filter(|row| row.seq > cursor && self.readable(row))
            .take(self.page_size)
            .collect();
        let last_delivered = page.last().map_or(cursor, |row| row.seq);
        let next = if stays {
            cursor
        } else if page.len() == self.page_size {
            last_delivered
        } else {
            last_delivered.max(self.last_seq)
        };
        answer(
            200,
            json!({
                "snapshots": page.iter().map(|row| row_json(row)).collect::<Vec<_>>(),
                "next_cursor": {"value": next.to_string()},
                "log_id": self.log_id,
            }),
        )
    }

    fn fetch(&self, body: &Value) -> Response {
        let named: Vec<&str> = body["record_ids"]
            .as_array()
            .map(|ids| ids.iter().filter_map(Value::as_str).collect())
            .unwrap_or_default();
        let rows: Vec<Value> = self
            .log
            .iter()
            .filter(|row| named.contains(&row.record_id.as_str()))
            .filter(|row| self.readable(row))
            .map(row_json)
            .collect();
        answer(
            200,
            json!({"snapshots": rows, "next_cursor": {"value": null}}),
        )
    }

    /// A record's `DELETE`, `rest` the path after `/sync/records/`: the
    /// id, then `?applied_seq=n`.
    fn purge_named(&mut self, rest: &str) -> Response {
        let (record_id, query) = rest.split_once('?').unwrap_or((rest, ""));
        let applied_seq = query
            .strip_prefix("applied_seq=")
            .and_then(|value| value.parse::<i64>().ok())
            .filter(|seq| *seq >= 0);
        let Some(applied_seq) = applied_seq else {
            return answer(400, json!({"error": "applied_seq_invalid"}));
        };
        let changed = self.log.iter().any(|row| {
            row.record_id == record_id && !row.deleted && row.seq > applied_seq
        });
        if changed {
            return answer(409, json!({"error": "record_changed"}));
        }
        self.purge(record_id)
    }

    /// Every live row of the record goes and a tombstone replaces any
    /// older one; a record with no live row left is answered 0 and spends
    /// no seq, as the backend answers a retry.
    fn purge(&mut self, record_id: &str) -> Response {
        let before = self.log.len();
        self.log
            .retain(|row| row.record_id != record_id || row.deleted);
        let purged = before - self.log.len();
        if purged == 0 {
            return answer(200, json!({"purged_count": 0}));
        }
        self.log.retain(|row| row.record_id != record_id);
        self.last_seq += 1;
        let seq = self.last_seq;
        self.log.push(StoredRow {
            seq,
            record_id: record_id.to_owned(),
            content_json: None,
            deleted: true,
            client_change_id: format!("tombstone-{seq}"),
            kind: None,
        });
        answer(200, json!({"purged_count": purged}))
    }

    /// The account's bytes: its rows and its blobs summed, and never a
    /// figure that says which note holds what (ADR-0014 r4).
    fn storage(&self) -> Response {
        let rows: i64 = self.log.iter().map(StoredRow::bytes).sum();
        let stored: Vec<&Vec<u8>> = self
            .blobs
            .values()
            .filter_map(|blob| match blob {
                Blob::Stored(bytes) => Some(bytes),
                Blob::Deleted => None,
            })
            .collect();
        let blob_bytes: i64 = stored.iter().map(|b| b.len() as i64).sum();
        let total = rows + blob_bytes;
        let mut figure = json!({
            "snapshots": {"count": self.log.len(), "bytes": rows},
            "blobs": {"count": stored.len(), "bytes": blob_bytes},
            "total_bytes": total,
        });
        if let Some(limit) = self.limit_bytes {
            figure["limit_bytes"] = json!(limit);
        }
        answer(200, figure)
    }
}

fn pushed_from(row: &Value) -> Pushed {
    Pushed {
        client_change_id: row["client_change_id"]
            .as_str()
            .unwrap_or("")
            .to_owned(),
        record_id: row["record_id"].as_str().unwrap_or("").to_owned(),
        content_json: row["content_json"].as_str().unwrap_or("").to_owned(),
        kind: row["kind"].as_str().map(str::to_owned),
        pulled_through_seq: row["pulled_through_seq"].as_i64(),
        cuts_history: row["cuts_history"].as_bool().unwrap_or(false),
    }
}

/// What `kind` and `pulled_through_seq` say together, or nothing when the
/// two are a shape the server stores.
fn shape_fault(row: &Pushed, last_seq_before: i64) -> Option<&'static str> {
    match (row.kind.as_deref(), row.pulled_through_seq) {
        (Some("checkpoint"), None) => Some("pulled_through_seq_missing"),
        (Some("delta"), Some(_)) => Some("pulled_through_seq_unexpected"),
        (Some("checkpoint"), Some(p)) if p < 0 || p > last_seq_before => {
            Some("pulled_through_seq_out_of_range")
        }
        (Some("checkpoint" | "delta"), _) => None,
        _ => Some("kind_invalid"),
    }
}

fn behind_fault(row: &Pushed, newest_checkpoint: i64) -> Option<&'static str> {
    match (row.kind.as_deref(), row.pulled_through_seq) {
        (Some("checkpoint"), Some(p)) if p < newest_checkpoint => {
            Some("pulled_through_seq_behind_checkpoint")
        }
        _ => None,
    }
}

/// Read after the rest of the shape, so a delta carrying both a position
/// and the flag comes back for the position.
fn cut_fault(row: &Pushed) -> Option<&'static str> {
    (row.cuts_history && row.kind.as_deref() == Some("delta"))
        .then_some("cuts_history_unexpected")
}

fn row_json(row: &StoredRow) -> Value {
    let mut value = json!({
        "seq": row.seq,
        "record_id": row.record_id,
        "deleted": row.deleted,
        "client_change_id": row.client_change_id,
    });
    if let Some(content) = &row.content_json {
        value["content_json"] = json!(content);
    }
    if let Some(kind) = &row.kind {
        value["kind"] = json!(kind);
    }
    value
}
