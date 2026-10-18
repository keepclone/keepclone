//! The account's devices and its API keys.
//!
//! **The server's list carries no names**, because a device's name is
//! the user's text and the server never reads one (ADR-0001). The name
//! lives in the account's own `devices` record and is joined onto the
//! list here, by the id the device enrolled under; naming a device is
//! `account/labels.rs`, since it is a record edit and not a call.

use keepclone_sync::{Clock, Http, Method, Request};

use super::keys::read;
use super::{Account, AccountError};
use crate::api::{ApiKeyRow, DEVICES_PATH, DeviceRow, KEYS_PATH, MintedKey};
use crate::device::DEVICE_ID_KEY;
use crate::secret::SecretString;

/// One device on the account, as a list shows it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DeviceListing {
    /// The row the account lists this device as, and what a revocation
    /// names. Not the device's own id.
    pub id: String,
    /// What the device calls itself, and what its name is stored under.
    pub device_id: String,
    /// The name some device gave it, `None` while it has none.
    pub name: Option<String>,
    /// When it enrolled, as the server timestamps it.
    pub created_at: String,
    pub last_seen_at: String,
    /// Whether this is the device asking, as the server says. A shell
    /// draws the row from it; the refusal to revoke this device does not
    /// rest on it while this database holds an id of its own.
    pub current: bool,
}

/// One API key, described without revealing it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiKeyListing {
    pub id: String,
    pub created_at: String,
    /// `None` for a key nothing has enrolled with yet.
    pub last_used_at: Option<String>,
}

/// A key, handed back exactly once: the server keeps a hash and cannot
/// show it again.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MintedApiKey {
    pub id: String,
    pub api_key: SecretString,
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Every device on the account, each with the name the account holds
    /// for it: [`Account::devices_request`] and
    /// [`Account::devices_answered`] in one call.
    pub async fn devices(
        &mut self,
    ) -> Result<Vec<DeviceListing>, AccountError> {
        let request = self.devices_request();
        let answer = self.engine.http().send(request).await;
        self.devices_answered(answer)
    }

    /// The call the device list is, for a caller that sends it itself.
    pub fn devices_request(&self) -> Request {
        self.account_request(Method::Get, DEVICES_PATH, Vec::new())
    }

    /// The list the server answered, each device named from the account's
    /// record as it reads now: the call may have been out while a rename
    /// ran.
    pub fn devices_answered(
        &mut self,
        answer: keepclone_sync::Answer,
    ) -> Result<Vec<DeviceListing>, AccountError> {
        let answer =
            Self::answered(answer)?.map_err(|refusal| self.refused(refusal))?;
        let rows: Vec<DeviceRow> = read(&answer, DEVICES_PATH)?;
        let names = self.device_names()?;
        Ok(rows
            .into_iter()
            .map(|row| DeviceListing {
                name: names.get(&row.device_id).cloned(),
                id: row.id,
                device_id: row.device_id,
                created_at: row.created_at,
                last_seen_at: row.last_seen_at,
                current: row.current,
            })
            .collect())
    }

    /// The id this device enrolled on the account under, as its database
    /// holds it. `None` on a database that moved here from another
    /// account without a sign-out — the move's clear took the id and put
    /// none back — and on one a start over bound from the kept keys,
    /// which bring no id with them ([`crate::start_over`]). Read and
    /// never minted, since a minted id is one the account does not list.
    pub(crate) fn own_device_id(&self) -> Result<Option<String>, AccountError> {
        Ok(self.engine.meta(DEVICE_ID_KEY)?)
    }

    /// Signs a device out for good, by the row id its listing carries.
    /// `false` where the account has no such row, which is what a device
    /// revoked from somewhere else in the meantime looks like.
    ///
    /// It keeps its name in the account's record: a name nothing on the
    /// list matches is shown nowhere, and a device that enrols again
    /// under the same id keeps what it was called.
    pub async fn revoke_device(
        &mut self,
        id: &str,
    ) -> Result<bool, AccountError> {
        let request = self.revoke_device_request(id);
        let answer = self.engine.http().send(request).await;
        self.revoke_answered(answer)
    }

    /// The revocation's call, for a caller that sends it itself.
    pub fn revoke_device_request(&self, id: &str) -> Request {
        let path = format!("{DEVICES_PATH}/{id}");
        self.account_request(Method::Delete, &path, Vec::new())
    }

    /// What a revocation's call came back with, a device's or an API
    /// key's: `false` for a 404.
    pub fn revoke_answered(
        &self,
        answer: keepclone_sync::Answer,
    ) -> Result<bool, AccountError> {
        match Self::answered(answer)? {
            Ok(_) => Ok(true),
            Err(refusal) if refusal.status == 404 => Ok(false),
            Err(refusal) => Err(self.refused(refusal)),
        }
    }

    /// Every API key on the account. The keys themselves are not here
    /// and cannot be: the server keeps a hash.
    pub async fn api_keys(
        &mut self,
    ) -> Result<Vec<ApiKeyListing>, AccountError> {
        let answer = self.engine.http().send(self.api_keys_request()).await;
        self.api_keys_answered(answer)
    }

    /// The call the key list is, for a caller that sends it itself.
    pub(crate) fn api_keys_request(&self) -> Request {
        self.account_request(Method::Get, KEYS_PATH, Vec::new())
    }

    /// The key list the server answered.
    pub(crate) fn api_keys_answered(
        &self,
        answer: keepclone_sync::Answer,
    ) -> Result<Vec<ApiKeyListing>, AccountError> {
        let answer =
            Self::answered(answer)?.map_err(|refusal| self.refused(refusal))?;
        let rows: Vec<ApiKeyRow> = read(&answer, KEYS_PATH)?;
        Ok(rows
            .into_iter()
            .map(|row| ApiKeyListing {
                id: row.id,
                created_at: row.created_at,
                last_used_at: row.last_used_at,
            })
            .collect())
    }

    /// Mints a key, for another device to enrol with or for a recovery
    /// kit to carry. It is returned once and never again.
    pub async fn mint_api_key(&mut self) -> Result<MintedApiKey, AccountError> {
        let answer = self.engine.http().send(self.mint_api_key_request());
        self.minted_api_key(answer.await)
    }

    /// The call a mint is, for a caller that sends it itself.
    pub(crate) fn mint_api_key_request(&self) -> Request {
        self.account_request(Method::Post, KEYS_PATH, Vec::new())
    }

    /// The key a mint answered.
    pub(crate) fn minted_api_key(
        &self,
        answer: keepclone_sync::Answer,
    ) -> Result<MintedApiKey, AccountError> {
        let answer =
            Self::answered(answer)?.map_err(|refusal| self.refused(refusal))?;
        let minted: MintedKey = read(&answer, KEYS_PATH)?;
        Ok(MintedApiKey {
            id: minted.id,
            api_key: minted.api_key,
        })
    }

    /// Revokes a key. Devices already enrolled keep working: a key is
    /// only used to enrol, so this signs nothing out (`doc/recovery.md`).
    /// `false` where the account has no such key.
    pub async fn revoke_api_key(
        &mut self,
        id: &str,
    ) -> Result<bool, AccountError> {
        let request = self.revoke_api_key_request(id);
        let answer = self.engine.http().send(request).await;
        self.revoke_answered(answer)
    }

    /// A key's revocation, for a caller that sends it itself and hands
    /// the answer to [`Account::revoke_answered`].
    pub(crate) fn revoke_api_key_request(&self, id: &str) -> Request {
        let path = format!("{KEYS_PATH}/{id}");
        self.account_request(Method::Delete, &path, Vec::new())
    }
}
