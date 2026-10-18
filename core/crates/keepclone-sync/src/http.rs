//! One request to the server, and what its status means for the pass.
//!
//! Two classifiers, because the same status means different things at
//! the two endpoints. For a record, a 404 or a 410 is a server nothing
//! here recognises. For a blob, a 404 says "not yet" and a 410 says
//! "gone for good" — opposite instructions to a device — and a 413 and a
//! 507 are a refusal of these bytes against a refusal of this account
//! (ADR-0014 §6, ADR-0035). A blob's 413 is that refusal only when its
//! body names `blob_too_large`: a proxy in front of the server answers
//! one of its own for bytes the server would take.

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub mod native;

use std::ops::ControlFlow;

use crate::SyncError;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::ports::{
    Carries, Clock, Http, Method, Request, Response, Unreachable,
};
use crate::status::{AccountState, PassOutcome};
use crate::store;
use crate::wire::{
    API_VERSION, API_VERSION_HEADER, BLOB_TOO_LARGE, LOG_ID_HEADER,
    LOG_RESTARTED, LOG_SEEN_HEADER, LogRestarted,
};

/// How an exchange came out, as the pass acts on it.
pub enum Exchange {
    /// A 2xx, with its body.
    Answered(Vec<u8>),
    /// The pass ends here and everything owed stays owed: unreachable,
    /// 5xx, 429, or a 426 or 401 recorded as the account's state.
    Ended(PassOutcome),
    /// The server refused the request as a whole, and will again: 400,
    /// 409, 413, 422.
    Refused(Refusal),
    /// A 409 `log_restarted`: the server was restored from an older
    /// backup, and the log goes on under `log_id`. Nothing of the call was
    /// carried out, and every call site hands it to the restart
    /// (`restart.rs`): read as a refusal, a push would hold its rows for
    /// good and a delete would fetch its record back.
    LogRestarted { log_id: String },
}

/// A refusal of a record call: its status, and the code its
/// `{"error": ...}` body names.
pub struct Refusal {
    pub status: u16,
    body: Vec<u8>,
}

impl Refusal {
    /// The code the body names; `None` for a body that names none, which
    /// a proxy's refusal is.
    pub fn code(&self) -> Option<String> {
        error_code(&self.body)
    }
}

/// The code an `{"error": ...}` body names; `None` for any other body.
fn error_code(body: &[u8]) -> Option<String> {
    #[derive(serde::Deserialize)]
    struct Body {
        error: String,
    }
    serde_json::from_slice::<Body>(body)
        .ok()
        .map(|body| body.error)
}

/// Whether a 413's body is the server's refusal of these bytes as past
/// its per-blob ceiling.
fn names_too_large(body: &[u8]) -> bool {
    error_code(body).as_deref() == Some(BLOB_TOO_LARGE)
}

/// How a blob call came out.
///
/// The three outcomes between [`BlobExchange::Answered`] and
/// [`BlobExchange::Ended`] are the ones a record call has no use for, and
/// each sends the device a different way: wait, stop, or stop until the
/// account has room.
pub enum BlobExchange {
    /// A 2xx: the bytes for a download, nothing for an upload or a
    /// delete.
    Answered(Vec<u8>),
    /// No route before the headers, a 5xx or a 429, a 426 or a 401. A
    /// delete and a download end their pass here, as a record call does.
    /// An upload ends only its pass's uploads on the first three, and the
    /// downloads go on; on a 426 or a 401 it ends the pass.
    Ended(PassOutcome),
    /// A 404: the account holds nothing at the address *yet*.
    NotYetStored,
    /// A 410: a device deleted the address and it stays refused.
    Deleted,
    /// The server's 413, naming `blob_too_large`: these bytes are past
    /// the per-blob ceiling.
    TooLarge,
    /// A 507: the account has no room, and the same bytes are taken the
    /// moment it does.
    AccountFull,
    /// Anything else the call is refused with — a hash the bytes do not
    /// have among them, a proxy's 403, a proxy's 413 that names no
    /// `blob_too_large`. It carries no status, because nothing a blob
    /// call does differs by which refusal it was.
    Refused,
    /// The server answered and the body never came whole: cut off, or
    /// stalled past its bound. An upload ends its pass's uploads as
    /// unreachable, and the downloads go on; a delete ends its pass as
    /// unreachable. A download puts that address off, since the failure
    /// is about the picture, not the route: a transfer goes on, and a
    /// drawing's own download is answered unreachable.
    BodyLost,
}

/// Why a call has no response to classify.
enum Stop {
    /// Unreachable before the headers, or a 426 or a 401: how the pass
    /// ends.
    Ended(PassOutcome),
    /// Unreachable after the headers: the server answered and the body
    /// did not come.
    BodyLost,
}

/// The statuses that say *this request* will never be accepted. Listed,
/// not "any 4xx": a 401 is a session, a 404 an address, a 429 "not now".
const REFUSED: [u16; 4] = [400, 409, 413, 422];

/// The identity a 409 `log_restarted` names, or none for any other
/// answer. A body naming the code and no identity is none too: it is no
/// restart this device could follow, and it stays the refusal it says it
/// is.
fn restarted_log(response: &Response) -> Option<String> {
    if response.status != 409 {
        return None;
    }
    let body = serde_json::from_slice::<LogRestarted>(&response.body).ok()?;
    (body.error == LOG_RESTARTED).then_some(body.log_id)
}

/// What a body is, as the one header that describes it. A request
/// without a body declares nothing.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ContentType {
    Json,
    OctetStream,
}

impl ContentType {
    fn header_value(self) -> &'static str {
        match self {
            Self::Json => "application/json",
            Self::OctetStream => "application/octet-stream",
        }
    }
}

/// What the port answered one request: the whole response, or why none
/// came. A step of the transfer is handed this after the call it asked
/// for came back, however long that took and whatever ran meanwhile.
pub type Answer = Result<Response, Unreachable>;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// An account call: the request a record step sends to the account
    /// rather than to its log, whose answer
    /// [`SyncEngine::record_answer_of`] reads.
    pub(crate) fn record_request(
        &self,
        method: Method,
        path: &str,
        body: Vec<u8>,
    ) -> Request {
        self.request(method, path, body, ContentType::Json, Carries::Nothing)
    }

    /// A sync call — a pull, a push, a fetch, a record's delete: a
    /// [`SyncEngine::record_request`] that also names the log it reads,
    /// as the cursor row holds it, so a server restored from an older
    /// backup finds out from this device (ADR-0045). No identity yet, no
    /// identity header; Seen always.
    pub(crate) fn log_request(
        &mut self,
        method: Method,
        path: &str,
        body: Vec<u8>,
    ) -> Result<Request, SyncError> {
        let cursor = self.storage.transaction(store::cursor)?;
        let mut request = self.record_request(method, path, body);
        if let Some(log_id) = cursor.log_id {
            request.headers.push((LOG_ID_HEADER.to_owned(), log_id));
        }
        let seen = cursor.log_seen.to_string();
        request.headers.push((LOG_SEEN_HEADER.to_owned(), seen));
        Ok(request)
    }

    /// What the answer to a record call means for the pass.
    ///
    /// **`log_restarted` is read here and nowhere else**, before any other
    /// reading of a 409, as a 401 and a 426 are read before any status:
    /// one place no call site can misread.
    pub(crate) fn record_answer_of(
        &mut self,
        answer: Answer,
    ) -> Result<Exchange, SyncError> {
        let response = match self.stop_or_response(answer)? {
            ControlFlow::Break(Stop::Ended(ended)) => {
                return Ok(Exchange::Ended(ended));
            }
            ControlFlow::Break(Stop::BodyLost) => {
                return Ok(Exchange::Ended(PassOutcome::Unreachable));
            }
            ControlFlow::Continue(response) => response,
        };
        let status = response.status;
        if let Some(log_id) = restarted_log(&response) {
            return Ok(Exchange::LogRestarted { log_id });
        }
        Ok(match status {
            200..=299 => Exchange::Answered(response.body),
            429 | 500..=599 => {
                Exchange::Ended(PassOutcome::ServerUnavailable { status })
            }
            _ if REFUSED.contains(&status) => Exchange::Refused(Refusal {
                status,
                body: response.body,
            }),
            _ => return Err(SyncError::UnexpectedStatus { status }),
        })
    }

    /// A call against a blob's address, saying which of its phases
    /// carries the picture.
    pub(crate) fn blob_request(
        &self,
        method: Method,
        path: &str,
        body: Vec<u8>,
    ) -> Request {
        let carries = match method {
            Method::Put => Carries::Upload,
            Method::Get => Carries::Download,
            Method::Post | Method::Delete => Carries::Nothing,
        };
        self.request(method, path, body, ContentType::OctetStream, carries)
    }

    /// What the answer to a blob call, one against a blob's address,
    /// means, as ADR-0014 reads the statuses rather than as a record
    /// does.
    pub(crate) fn blob_answer(
        &mut self,
        answer: Answer,
    ) -> Result<BlobExchange, SyncError> {
        let response = match self.stop_or_response(answer)? {
            ControlFlow::Break(Stop::Ended(ended)) => {
                return Ok(BlobExchange::Ended(ended));
            }
            ControlFlow::Break(Stop::BodyLost) => {
                return Ok(BlobExchange::BodyLost);
            }
            ControlFlow::Continue(response) => response,
        };
        let status = response.status;
        Ok(match status {
            200..=299 => BlobExchange::Answered(response.body),
            404 => BlobExchange::NotYetStored,
            410 => BlobExchange::Deleted,
            // Only the server's own 413 names the code. A proxy's, past a
            // limit below the server's cap, falls to `Refused`: the
            // picture stays owed and goes again once the proxy lets it.
            413 if names_too_large(&response.body) => BlobExchange::TooLarge,
            // Read before the 5xx sweep below, because 507 is the one
            // status in that range that says something about the
            // account rather than about the server (ADR-0035).
            507 => BlobExchange::AccountFull,
            429 | 500..=599 => {
                BlobExchange::Ended(PassOutcome::ServerUnavailable { status })
            }
            _ => BlobExchange::Refused,
        })
    }

    /// Takes out the two statuses that are the account's own state
    /// rather than an answer about what was asked for: they are recorded
    /// here, so every caller records them the same way.
    ///
    /// The rest is left to the classifier, because the ranges overlap:
    /// 507 sits inside the 5xx a record call reads as "the server is
    /// not answering right now".
    fn stop_or_response(
        &mut self,
        answer: Answer,
    ) -> Result<ControlFlow<Stop, Response>, SyncError> {
        let response = match answer {
            Ok(response) => response,
            Err(Unreachable::NotConnected | Unreachable::BeforeHeaders) => {
                let ended = Stop::Ended(PassOutcome::Unreachable);
                return Ok(ControlFlow::Break(ended));
            }
            Err(Unreachable::AfterHeaders) => {
                return Ok(ControlFlow::Break(Stop::BodyLost));
            }
        };
        Ok(match response.status {
            426 => {
                self.record_state(AccountState::UpgradeRequired)?;
                ControlFlow::Break(Stop::Ended(PassOutcome::UpgradeRequired))
            }
            401 => {
                self.record_state(AccountState::SignedOut)?;
                ControlFlow::Break(Stop::Ended(PassOutcome::SignedOut))
            }
            _ => ControlFlow::Continue(response),
        })
    }

    fn request(
        &self,
        method: Method,
        path: &str,
        body: Vec<u8>,
        content_type: ContentType,
        carries: Carries,
    ) -> Request {
        let mut headers = vec![
            (
                "Authorization".to_owned(),
                format!("Bearer {}", self.config.token),
            ),
            (API_VERSION_HEADER.to_owned(), API_VERSION.to_string()),
        ];
        if !body.is_empty() {
            headers.push((
                "Content-Type".to_owned(),
                content_type.header_value().to_owned(),
            ));
        }
        Request {
            method,
            url: format!("{}{path}", self.config.base_url),
            headers,
            body,
            carries,
        }
    }

    fn record_state(&mut self, state: AccountState) -> Result<(), SyncError> {
        let app_version = self.config.app_version.clone();
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            cursor.account_state = state;
            cursor.state_app_version = Some(app_version);
            store::save_cursor(db, &cursor)
        })
    }
}
