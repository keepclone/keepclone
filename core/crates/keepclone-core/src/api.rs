//! The account and auth endpoints as requests over the `Http` port.
//!
//! One place builds a request and one place reads an answer, so the
//! version header, the bearer token and the meaning of a status are
//! settled once rather than at each call. The two surfaces that call
//! these endpoints — the enrolment before an account is open, and the
//! account's own commands after — name the outcomes in their own
//! vocabulary, and take what they share from here.

use keepclone_sync::wire::{API_VERSION, API_VERSION_HEADER};
use keepclone_sync::{Carries, Http, Method, Request};
use serde::Deserialize;

use crate::secret::SecretString;

pub(crate) const SERVER_INFO_PATH: &str = "/server/info";
pub(crate) const ACCOUNTS_PATH: &str = "/accounts";
pub(crate) const ENROL_PATH: &str = "/auth/enrol";
pub(crate) const KEY_MATERIAL_PATH: &str = "/account/key-material";
pub(crate) const RESTORE_KEY_MATERIAL_PATH: &str =
    "/account/key-material:restore";
// The account's own commands, and so the endpoints only they call, are
// native while the `Account` is.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub(crate) const DEVICES_PATH: &str = "/auth/devices";
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub(crate) const KEYS_PATH: &str = "/auth/keys";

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
pub(crate) type Answer = Result<Vec<u8>, Refusal>;

/// What every endpoint answers the same way, whatever it was asked.
///
/// None of these is about the account or the command: the device is
/// offline, the server is not serving, or this build is below the floor.
/// Each surface turns them into its own error, so a caller matches on
/// one enum and not on a status.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Wire {
    /// No answer at all: the expected state of a device offline.
    Unreachable,
    /// A 5xx or a 429 — try later, with nothing changed.
    ServerUnavailable { status: u16 },
    /// A 426: this build is below the server's floor (ADR-0029), which
    /// no retry fixes.
    UpgradeRequired { min_api_version: u32 },
}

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
) -> Result<Answer, Wire> {
    let request = build(base_url, method, path, token, body);
    classify(http.send(request).await)
}

/// The request [`call`] sends, for a caller that sends it itself and
/// hands the answer to [`classify`]: a command that waits at the network
/// without holding the core.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub(crate) fn request(
    base_url: &str,
    method: Method,
    path: &str,
    token: Option<&str>,
    body: Vec<u8>,
) -> Request {
    build(base_url, method, path, token, body)
}

/// What the port answered one call, classified as [`call`] classifies it.
pub(crate) fn classify(
    answered: Result<keepclone_sync::Response, keepclone_sync::Unreachable>,
) -> Result<Answer, Wire> {
    let Ok(response) = answered else {
        return Err(Wire::Unreachable);
    };
    match response.status {
        200..=299 => Ok(Ok(response.body)),
        426 => Err(Wire::UpgradeRequired {
            min_api_version: min_api_version(&response.body),
        }),
        429 | 500..=599 => Err(Wire::ServerUnavailable {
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
        carries: Carries::Nothing,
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
    pub api_key: SecretString,
}

/// This device's session on the account.
#[derive(Clone, Debug, Deserialize)]
pub(crate) struct Session {
    pub token: SecretString,
    pub account_id: String,
}

#[derive(Deserialize)]
pub(crate) struct KeyMaterialBody {
    pub material_json: String,
}

/// Reads an answer's body as what the endpoint promises, `None` when it
/// is not that shape — a server of another version, or not this server.
pub(crate) fn parse<T: serde::de::DeserializeOwned>(body: &[u8]) -> Option<T> {
    serde_json::from_slice(body).ok()
}

/// A body naming one document the server relays and never reads.
#[derive(serde::Serialize)]
pub(crate) struct KeyMaterialDocument<'a> {
    pub material_json: &'a str,
}

/// One device on the account, as the server lists it. The name is not
/// here: it lives in the account's own `devices` record, matched by
/// `device_id` (ADR-0001).
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
#[derive(Clone, Debug, Deserialize)]
pub(crate) struct DeviceRow {
    pub id: String,
    pub device_id: String,
    pub created_at: String,
    pub last_seen_at: String,
    pub current: bool,
}

/// One API key, described without revealing it.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
#[derive(Clone, Debug, Deserialize)]
pub(crate) struct ApiKeyRow {
    pub id: String,
    pub created_at: String,
    pub last_used_at: Option<String>,
}

/// A key, returned exactly once.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
#[derive(Clone, Debug, Deserialize)]
pub(crate) struct MintedKey {
    pub id: String,
    pub api_key: SecretString,
}
