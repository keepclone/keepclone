//! The secrets an open account can change: the passphrase, and the
//! recovery kit it can show again.
//!
//! **Neither changes a key.** A passphrase is a second sealed copy of
//! the same keyring, added, replaced or dropped; showing the kit mints
//! an API key and reads the recovery code out of the keyring this device
//! already holds (ADR-0020). Nothing here re-encrypts a record, writes a
//! record, or touches this device's own database.

use keepclone_crypto::kdf::PassphraseCost;
use keepclone_crypto::keyring::{KeyMaterial, Keyring};
use keepclone_crypto::vault;
use keepclone_document::Settings;
use keepclone_sync::{Clock, Http, Method, Request};

use super::{Account, AccountError};
use crate::api::{
    self, KEY_MATERIAL_EXISTS, KEY_MATERIAL_PATH, KeyMaterialBody,
    KeyMaterialDocument, NO_KEY_MATERIAL, RESTORE_KEY_MATERIAL_PATH, Refusal,
};
use crate::secret::SecretString;

/// The settled Argon2id cost (`doc/encryption.md`). It is written into
/// the wrap, so raising it later invalidates nothing already stored;
/// `p` stays 1 because every device computes the lanes one after another,
/// where more of them only make a guess cheaper for an attacker
/// (ADR-0020 r5).
const SETTLED_COST: PassphraseCost = PassphraseCost {
    memory_kib: 65536,
    iterations: 2,
    parallelism: 1,
};

/// One artifact, shown as one thing: what gets a person back onto their
/// account from nothing (`doc/recovery.md`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RecoveryKit {
    pub server_url: String,
    /// Minted as the kit is shown, and returned exactly once.
    pub api_key: SecretString,
    /// Key material: the only opener of an account with no passphrase.
    pub recovery_code: SecretString,
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Whether the account carries a passphrase wrap, read from the
    /// server rather than from this device: another device may have set
    /// or removed one since this one last looked.
    pub async fn has_passphrase(&mut self) -> Result<bool, AccountError> {
        let answer = self.engine.http().send(self.key_material_request());
        Ok(self.key_material_answered(answer.await)?.has_passphrase())
    }

    /// Sets the account's passphrase, or replaces the one it has:
    /// [`Account::key_material_request`],
    /// [`Account::passphrase_set_request`] and
    /// [`Account::key_material_replaced`] in one call.
    ///
    /// `current` is the passphrase in force, and the recovery code is
    /// accepted there too — which is what a person who has forgotten the
    /// passphrase types (`doc/recovery.md`). It may be `None` only while
    /// the account has no passphrase, where there is nothing to prove.
    pub async fn set_passphrase(
        &mut self,
        current: Option<&str>,
        passphrase: &str,
    ) -> Result<(), AccountError> {
        let read = self.engine.http().send(self.key_material_request());
        let request =
            self.passphrase_set_request(read.await, current, passphrase)?;
        let written = self.engine.http().send(request).await;
        self.key_material_replaced(written)
    }

    /// Removes the passphrase, leaving the recovery code as the way in.
    /// The recovery wrap is untouched, so every device goes on working.
    pub async fn remove_passphrase(
        &mut self,
        current: Option<&str>,
    ) -> Result<(), AccountError> {
        let read = self.engine.http().send(self.key_material_request());
        let request = self.passphrase_removed_request(read.await, current)?;
        let written = self.engine.http().send(request).await;
        self.key_material_replaced(written)
    }

    /// The recovery kit, with a freshly minted API key in it.
    ///
    /// Showing the kit mints a key on purpose: the one in the kit that
    /// was saved may be written down somewhere, and a person asking for
    /// the kit again is about to save this one instead. The old keys
    /// stay until they are revoked from the keys list.
    pub async fn recovery_kit(&mut self) -> Result<RecoveryKit, AccountError> {
        let answer = self.engine.http().send(self.mint_api_key_request());
        self.recovery_kit_answered(answer.await)
    }

    /// The kit around the key a mint answered.
    pub(crate) fn recovery_kit_answered(
        &self,
        answer: keepclone_sync::Answer,
    ) -> Result<RecoveryKit, AccountError> {
        let minted = self.minted_api_key(answer)?;
        Ok(RecoveryKit {
            server_url: self.server.base_url.clone(),
            api_key: minted.api_key,
            recovery_code: self.own_recovery_code(),
        })
    }

    /// Puts the account's key material back, from the keyring this
    /// device already holds, on a device that is already signed in.
    ///
    /// The repair the enrolment makes needs an API key because it runs
    /// before there is a session; this one runs over the device token
    /// and needs nothing typed. The recovery code lives inside the
    /// keyring, so the whole document is rebuilt with a recovery wrap
    /// alone: a passphrase wrap is sealed under a secret only the user
    /// has and is deliberately not invented (`doc/recovery.md`).
    ///
    /// `false` where the account already held its keys, which is what a
    /// repair another device made a moment earlier looks like — the
    /// account has them either way, so it is not a failure.
    pub async fn restore_key_material(&mut self) -> Result<bool, AccountError> {
        let request = self.restore_key_material_request()?;
        let answer = self.engine.http().send(request).await;
        self.key_material_restored(answer)
    }

    /// The repair's call: the document rebuilt from this device's
    /// keyring, which needs no stretch. Refused before any call when the
    /// keyring cannot be written out.
    pub(crate) fn restore_key_material_request(
        &self,
    ) -> Result<Request, AccountError> {
        let material = vault::material_for(self.engine.keyring())
            .map_err(|_| AccountError::KeysUnusable)?;
        let body = material_body(&material)?;
        Ok(self.account_request(Method::Post, RESTORE_KEY_MATERIAL_PATH, body))
    }

    /// What the repair's call came back with: `false` where the account
    /// already held its keys.
    pub(crate) fn key_material_restored(
        &self,
        answer: keepclone_sync::Answer,
    ) -> Result<bool, AccountError> {
        match Self::answered(answer)? {
            Ok(_) => Ok(true),
            Err(refusal) if refusal.is(409, KEY_MATERIAL_EXISTS) => Ok(false),
            Err(refusal) => Err(self.refused(refusal)),
        }
    }

    /// Whether some device has said the kit is saved. It is the
    /// account's answer, not this device's, so one device satisfies the
    /// standing prompt for all of them.
    pub fn recovery_kit_saved(&mut self) -> Result<bool, AccountError> {
        Ok(Settings::over(self.settings_record()?).recovery_kit_saved())
    }

    /// Records that the kit is saved. It never goes back to false: a kit
    /// that was saved once was out of the app, and nothing here can know
    /// it was destroyed.
    pub fn mark_recovery_kit_saved(&mut self) -> Result<(), AccountError> {
        let now = self.seconds();
        let mut settings = Settings::over(self.settings_record()?);
        if settings.recovery_kit_saved() {
            return Ok(());
        }
        settings.mark_recovery_kit_saved(now)?;
        let settings_id = self.settings_id().to_owned();
        Ok(self.engine.write_map(
            &settings_id,
            keepclone_sync::RecordType::Settings,
            settings.record(),
        )?)
    }

    /// This device's copy of the account's recovery code, wrapped so a
    /// copy taken out of the keyring is wiped when it goes out of scope.
    fn own_recovery_code(&self) -> SecretString {
        SecretString::from(self.engine.keyring().recovery_code.clone())
    }

    /// The read of the account's key material, for a caller that sends
    /// it itself and hands the answer to
    /// [`Account::key_material_answered`].
    pub(crate) fn key_material_request(&self) -> Request {
        self.account_request(Method::Get, KEY_MATERIAL_PATH, Vec::new())
    }

    /// The account's key material, as the server answered it.
    pub(crate) fn key_material_answered(
        &self,
        answer: keepclone_sync::Answer,
    ) -> Result<KeyMaterial, AccountError> {
        let answer =
            Self::answered(answer)?.map_err(|refusal| {
                match refusal.is(404, NO_KEY_MATERIAL) {
                    true => AccountError::NoKeyMaterial,
                    false => self.refused(refusal),
                }
            })?;
        let held: KeyMaterialBody = read(&answer, KEY_MATERIAL_PATH)?;
        KeyMaterial::decode(&held.material_json)
            .map_err(|_| AccountError::KeysUnusable)
    }

    /// The write that sets or replaces the passphrase, built on the key
    /// material the read answered: opened with `current`, then sealed
    /// again under `passphrase`.
    ///
    /// **Both are Argon2id at the settled cost**, so this runs one
    /// stretch where no passphrase was set and two where one is
    /// replaced, on the caller's thread (`doc/encryption.md`).
    pub(crate) fn passphrase_set_request(
        &self,
        read: keepclone_sync::Answer,
        current: Option<&str>,
        passphrase: &str,
    ) -> Result<Request, AccountError> {
        let (material, keyring) = self.opened_material(read, current)?;
        let rewrapped = vault::with_passphrase(
            &keyring,
            &material,
            passphrase,
            SETTLED_COST,
        )
        .map_err(|_| AccountError::KeysUnusable)?;
        self.replace_request(&rewrapped)
    }

    /// The write that removes the passphrase, built on the key material
    /// the read answered once `current` has opened it: one stretch where
    /// a passphrase is set.
    pub(crate) fn passphrase_removed_request(
        &self,
        read: keepclone_sync::Answer,
        current: Option<&str>,
    ) -> Result<Request, AccountError> {
        let (material, _) = self.opened_material(read, current)?;
        self.replace_request(&vault::without_passphrase(&material))
    }

    /// What the write of rewrapped key material came back with.
    pub(crate) fn key_material_replaced(
        &self,
        answer: keepclone_sync::Answer,
    ) -> Result<(), AccountError> {
        Self::answered(answer)?.map_err(|refusal| {
            match refusal.is(404, NO_KEY_MATERIAL) {
                true => AccountError::NoKeyMaterial,
                false => self.refused(refusal),
            }
        })?;
        Ok(())
    }

    /// The stored material and the keyring it opens.
    ///
    /// **The server's document is what is opened, not this device's
    /// copy.** A rewrap replaces the whole document, so it has to be
    /// built on the one that is there — and opening it is what proves
    /// the secret the caller gave.
    fn opened_material(
        &self,
        read: keepclone_sync::Answer,
        secret: Option<&str>,
    ) -> Result<(KeyMaterial, Keyring), AccountError> {
        let material = self.key_material_answered(read)?;
        let own_code = self.own_recovery_code();
        let secret = match secret {
            Some(secret) => secret,
            None if material.has_passphrase() => {
                return Err(AccountError::SecretRequired);
            }
            None => own_code.reveal(),
        };
        let keyring = vault::unlock(&material, secret)
            .map_err(|_| AccountError::WrongSecret)?;
        Ok((material, keyring))
    }

    /// The write that replaces the account's key material with the
    /// rewrapped document.
    fn replace_request(
        &self,
        material: &KeyMaterial,
    ) -> Result<Request, AccountError> {
        let body = material_body(material)?;
        Ok(self.account_request(Method::Put, KEY_MATERIAL_PATH, body))
    }
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// A call to this account's server, with the token it was opened
    /// with, for a caller that sends it itself — over the port the engine
    /// sends its rows through — and hands the answer to
    /// [`Account::answered`].
    pub(super) fn account_request(
        &self,
        method: Method,
        path: &str,
        body: Vec<u8>,
    ) -> Request {
        api::request(
            &self.server.base_url,
            method,
            path,
            Some(self.server.token.reveal()),
            body,
        )
    }

    /// What such a request came back with: the endpoint's answer or its
    /// refusal, or the failure every call shares.
    pub(super) fn answered(
        answer: keepclone_sync::Answer,
    ) -> Result<api::Answer, AccountError> {
        Ok(api::classify(answer)?)
    }

    /// A refusal on a call that carried the token: 401 is the session,
    /// and anything else is the endpoint's own.
    pub(super) fn refused(&self, refusal: Refusal) -> AccountError {
        match refusal.status {
            401 => AccountError::SignedOut,
            status => {
                AccountError::Server(format!("{status} {}", refusal.error))
            }
        }
    }
}

/// Key material as the body the server stores it under.
fn material_body(material: &KeyMaterial) -> Result<Vec<u8>, AccountError> {
    let document = material.encode().map_err(|_| AccountError::KeysUnusable)?;
    let body = KeyMaterialDocument {
        material_json: &document,
    };
    serde_json::to_vec(&body).map_err(|_| AccountError::KeysUnusable)
}

/// Reads an answer as what the endpoint promises.
pub(super) fn read<T: serde::de::DeserializeOwned>(
    body: &[u8],
    path: &str,
) -> Result<T, AccountError> {
    api::parse(body).ok_or_else(|| {
        AccountError::Server(format!("the answer to {path} was not understood"))
    })
}
