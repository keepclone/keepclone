//! One request to the server, and what its status means for the pass.

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub mod native;

use crate::SyncError;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::ports::{Clock, Http, Method, Request};
use crate::status::{AccountState, PassOutcome};
use crate::store;
use crate::wire::{API_VERSION, API_VERSION_HEADER};

/// How an exchange came out, as the pass acts on it.
pub enum Exchange {
    /// A 2xx, with its body.
    Answered(Vec<u8>),
    /// The pass ends here and everything owed stays owed: unreachable,
    /// 5xx, 429, or a 426 or 401 recorded as the account's state.
    Ended(PassOutcome),
    /// The server refused the request as a whole, and will again: 400,
    /// 409, 413, 422.
    Refused(u16),
}

/// The statuses that say *this request* will never be accepted. Listed,
/// not "any 4xx": a 401 is a session, a 404 an address, a 429 "not now".
const REFUSED: [u16; 4] = [400, 409, 413, 422];

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    pub(crate) async fn exchange(
        &mut self,
        method: Method,
        path: &str,
        body: Vec<u8>,
    ) -> Result<Exchange, SyncError> {
        let request = self.request(method, path, body);
        let Ok(response) = self.http.send(request).await else {
            return Ok(Exchange::Ended(PassOutcome::Unreachable));
        };
        let status = response.status;
        Ok(match status {
            200..=299 => Exchange::Answered(response.body),
            426 => {
                self.record_state(AccountState::UpgradeRequired)?;
                Exchange::Ended(PassOutcome::UpgradeRequired)
            }
            401 => {
                self.record_state(AccountState::SignedOut)?;
                Exchange::Ended(PassOutcome::SignedOut)
            }
            429 | 500..=599 => {
                Exchange::Ended(PassOutcome::ServerUnavailable { status })
            }
            _ if REFUSED.contains(&status) => Exchange::Refused(status),
            _ => return Err(SyncError::UnexpectedStatus { status }),
        })
    }

    fn request(&self, method: Method, path: &str, body: Vec<u8>) -> Request {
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
                "application/json".to_owned(),
            ));
        }
        Request {
            method,
            url: format!("{}{path}", self.config.base_url),
            headers,
            body,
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
