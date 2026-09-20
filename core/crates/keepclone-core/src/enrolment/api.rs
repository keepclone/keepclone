//! The account and auth endpoints as requests over the `Http` port.
//!
//! One place builds a request and one place reads an answer, so the
//! version header, the bearer token and the meaning of a status are
//! settled once rather than at each call.

use keepclone_sync::wire::{API_VERSION, API_VERSION_HEADER};
use keepclone_sync::{Http, Method, Request};
use serde::Deserialize;

use super::EnrolmentError;

pub(crate) const SERVER_INFO_PATH: &str = "/server/info";
pub(crate) const ACCOUNTS_PATH: &str = "/accounts";
pub(crate) const ENROL_PATH: &str = "/auth/enrol";
pub(crate) const KEY_MATERIAL_PATH: &str = "/account/key-material";
pub(crate) const RESTORE_KEY_MATERIAL_PATH: &str =
    "/account/key-material:restore";

/// The refusals this side of the API names.
pub(crate) const NO_KEY_MATERIAL: &str = "no_key_material";
pub(crate) const KEY_MATERIAL_EXISTS: &str = "key_material_exists";
pub(crate) const ACCOUNT_HAS_RECORDS: &str = "account_has_records";

/// A server that answered something other than success.
///
/// `error` is the code the API's one error body carries, empty when the
/// answer had none.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Refusal {
    pub status: u16,
    pub error: String,
}

impl Refusal {
    pub(crate) fn is(&self, status: u16, error: &str) -> bool {
        self.status == status && self.error == error
    }
}

/// What a call came back with: a body, or a refusal a caller reads.
///
/// Everything that means the same thing at every endpoint — no answer at
/// all, the server saying "not now", a build below the API floor — is an
/// [`EnrolmentError`] already and never reaches a caller as a status.
pub(crate) type Answer = Result<Vec<u8>, Refusal>;

/// Sends one call and classifies its answer.
///
/// `token` is the device token where the endpoint needs one; only
/// `/server/info` goes without the version header, because it is the one
/// answer a client below the floor still has to be able to read
/// (ADR-0029).
pub(crate) async fn call<H: Http>(
    http: &H,
    base_url: &str,
    method: Method,
    path: &str,
    token: Option<&str>,
    body: Vec<u8>,
) -> Result<Answer, EnrolmentError> {
    let request = build(base_url, method, path, token, body);
    let Ok(response) = http.send(request).await else {
        return Err(EnrolmentError::Unreachable);
    };
    match response.status {
        200..=299 => Ok(Ok(response.body)),
        426 => Err(EnrolmentError::UpgradeRequired {
            min_api_version: min_api_version(&response.body),
        }),
        429 | 500..=599 => Err(EnrolmentError::ServerUnavailable {
            status: response.status,
        }),
        status => Ok(Err(Refusal {
            status,
            error: error_code(&response.body),
        })),
    }
}

fn build(
    base_url: &str,
    method: Method,
    path: &str,
    token: Option<&str>,
    body: Vec<u8>,
) -> Request {
    let mut headers = Vec::new();
    if path != SERVER_INFO_PATH {
        headers.push((API_VERSION_HEADER.to_owned(), API_VERSION.to_string()));
    }
    if let Some(token) = token {
        headers.push(("Authorization".to_owned(), format!("Bearer {token}")));
    }
    if !body.is_empty() {
        headers
            .push(("Content-Type".to_owned(), "application/json".to_owned()));
    }
    Request {
        method,
        url: format!("{base_url}{path}"),
        headers,
        body,
    }
}

#[derive(Deserialize)]
struct ErrorBody {
    #[serde(default)]
    error: String,
    #[serde(default)]
    min_api_version: u32,
}

fn error_code(body: &[u8]) -> String {
    serde_json::from_slice::<ErrorBody>(body)
        .map(|parsed| parsed.error)
        .unwrap_or_default()
}

/// The floor the server named, `API_VERSION + 1` when it named none: a
/// server that refuses this build wants something newer than it, and the
/// shell has a number to show either way.
fn min_api_version(body: &[u8]) -> u32 {
    match serde_json::from_slice::<ErrorBody>(body) {
        Ok(parsed) if parsed.min_api_version > 0 => parsed.min_api_version,
        _ => API_VERSION + 1,
    }
}

/// What the server says about itself, before any secret is typed into it.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct ServerInfo {
    /// Whether this server lets anyone create an account on it.
    pub registration_open: bool,
    pub api_version: u32,
    /// The oldest generation it still answers.
    pub min_api_version: u32,
    /// `keepclone` on a server that is one.
    pub service: String,
}

/// A brand new account, and the only copy of its first API key.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct CreatedAccount {
    pub account_id: String,
    /// Shown once and never retrievable: it goes into the recovery kit.
    pub api_key: String,
}

/// This device's session on the account.
#[derive(Clone, Debug, Deserialize)]
pub(crate) struct Session {
    pub token: String,
    pub account_id: String,
}

#[derive(Deserialize)]
pub(crate) struct KeyMaterialBody {
    pub material_json: String,
}

/// Reads an answer's body as what the endpoint promises.
pub(crate) fn parse<T: serde::de::DeserializeOwned>(
    body: &[u8],
    path: &str,
) -> Result<T, EnrolmentError> {
    serde_json::from_slice(body).map_err(|_| EnrolmentError::NotUnderstood {
        path: path.to_owned(),
    })
}
