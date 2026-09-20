//! The account's devices and its API keys.
//!
//! **The server's list carries no names**, because a device's name is
//! the user's text and the server never reads one (ADR-0001). The name
//! lives in the account's own `devices` record and is joined onto the
//! list here, by the id the device enrolled under; naming a device is
//! `account/labels.rs`, since it is a record edit and not a call.

use keepclone_sync::{Clock, Http, Method};

use super::keys::read;
use super::{Account, AccountError};
use crate::api::{ApiKeyRow, DEVICES_PATH, DeviceRow, KEYS_PATH, MintedKey};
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
    /// Whether this is the device asking.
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
    /// for it.
    pub async fn devices(
        &mut self,
    ) -> Result<Vec<DeviceListing>, AccountError> {
        let answer = self
            .send(Method::Get, DEVICES_PATH, Vec::new())
            .await?
            .map_err(|refusal| self.refused(refusal))?;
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
        self.revoke(&format!("{DEVICES_PATH}/{id}")).await
    }

    /// Every API key on the account. The keys themselves are not here
    /// and cannot be: the server keeps a hash.
    pub async fn api_keys(
        &mut self,
    ) -> Result<Vec<ApiKeyListing>, AccountError> {
        let answer = self
            .send(Method::Get, KEYS_PATH, Vec::new())
            .await?
            .map_err(|refusal| self.refused(refusal))?;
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
        let answer = self
            .send(Method::Post, KEYS_PATH, Vec::new())
            .await?
            .map_err(|refusal| self.refused(refusal))?;
        let minted: MintedKey = read(&answer, KEYS_PATH)?;
        Ok(MintedApiKey {
            id: minted.id,
            api_key: minted.api_key,
        })
    }

    /// Revokes a key. Devices already enrolled keep working: a key is
    /// only used to enrol, so this signs nothing out (`doc/recovery.md`).
    pub async fn revoke_api_key(
        &mut self,
        id: &str,
    ) -> Result<bool, AccountError> {
        self.revoke(&format!("{KEYS_PATH}/{id}")).await
    }

    /// A delete whose 404 is an answer rather than a failure.
    async fn revoke(&mut self, path: &str) -> Result<bool, AccountError> {
        match self.send(Method::Delete, path, Vec::new()).await? {
            Ok(_) => Ok(true),
            Err(refusal) if refusal.status == 404 => Ok(false),
            Err(refusal) => Err(self.refused(refusal)),
        }
    }
}
