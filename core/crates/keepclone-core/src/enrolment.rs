//! Everything between a server address and an open account: what a shell
//! can do before it holds one.
//!
//! The endpoints it calls are `api.rs`, which the account's own
//! commands call too.
//!
//! **No key ever crosses this boundary except the keyring a shell puts
//! straight into its secret store.** A secret the user typed comes in,
//! the account's keys are built or opened here, and what goes back out is
//! an account id, a device id and the state a screen shows.
//!
//! It speaks through the `Http` port alone, so the same code enrols a
//! phone through the platform's client and a browser through `fetch`.

use keepclone_crypto::keyring::{KeyMaterial, Keyring};
use keepclone_crypto::record_ids::settings_id;
use keepclone_crypto::{UnlockFailure, vault};
use keepclone_sync::wire::{SERVER_INFO_PATH, SERVICE};
use keepclone_sync::{Http, Method};
use zeroize::Zeroizing;

use crate::api::{
    self, ACCOUNT_HAS_RECORDS, ACCOUNTS_PATH, ENROL_PATH, KEY_MATERIAL_EXISTS,
    KEY_MATERIAL_PATH, KeyMaterialBody, KeyMaterialDocument, NO_KEY_MATERIAL,
    RESTORE_KEY_MATERIAL_PATH, Session, Wire, call, parse,
};
pub use crate::api::{CreatedAccount, ServerInfo};
use crate::device::{
    DeviceError, account_settings_id, device_id, set_account_settings_id,
    set_device_id, set_server_base_url,
};
use crate::ports::{
    DEVICE_TOKEN_ENTRY, KEYRING_ENTRY, SERVER_BASE_URL_ENTRY, SecureStore,
    SecureStoreError,
};
use crate::secret::SecretString;
use crate::server_address::may_carry_a_credential;
use crate::storage::{Storage, StorageError};

/// The device, once it is on an account.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Enrolled {
    pub account_id: String,
    /// The id this device is listed under on the account it just joined.
    pub device_id: String,
}

/// A device's way onto an account, and off it again.
///
/// It holds the three things that outlive one command: the database this
/// device keeps the account in, the port it talks to servers through, and
/// the secret store the token and the keyring end up in.
pub struct Enrolment<H: Http, S: SecureStore> {
    storage: Storage,
    http: H,
    secrets: S,
}

impl<H: Http, S: SecureStore> Enrolment<H, S> {
    /// Over `storage`, migrated here if it is not yet: the `meta` rows
    /// this device reads cannot be read before the table exists.
    pub fn new(
        mut storage: Storage,
        http: H,
        secrets: S,
    ) -> Result<Self, EnrolmentError> {
        storage.migrate()?;
        Ok(Self {
            storage,
            http,
            secrets,
        })
    }

    /// What the server at `base_url` says about itself. The one call that
    /// needs no credentials and declares no API version, so an app too
    /// old for the server can still read why (ADR-0029).
    pub async fn server_info(
        &self,
        base_url: &str,
    ) -> Result<ServerInfo, EnrolmentError> {
        server_info_over(&self.http, base_url).await
    }

    /// Creates an account and returns the only copy of its first API key.
    ///
    /// Nothing is prompted for and no key material exists yet: the
    /// enrolment that follows generates the keyring and adopts the
    /// account with it (`doc/encryption.md`).
    ///
    /// `plain_http_confirmed` is the person's agreement to receive the
    /// key over a link that is not encrypted: without it, an address
    /// that is not `https://` is
    /// [`EnrolmentError::PlainHttpNotConfirmed`] and nothing is sent
    /// (ADR-0044).
    pub async fn create_account(
        &self,
        base_url: &str,
        plain_http_confirmed: bool,
    ) -> Result<CreatedAccount, EnrolmentError> {
        create_account_over(&self.http, base_url, plain_http_confirmed).await
    }

    /// The database this lifecycle holds, for a caller that has to read
    /// what the device is bound to without giving the database up.
    ///
    /// Behind the same `cfg` as its one caller, the session: a browser
    /// build has no session yet, and an accessor nothing calls there is
    /// what `-D warnings` on the wasm line refuses.
    #[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
    pub(crate) fn storage(&self) -> &Storage {
        &self.storage
    }

    /// Puts this device on the account `api_key` opens, and leaves it
    /// able to sync: a token and the account's keyring in the secret
    /// store, and a database holding this account's records and no other.
    ///
    /// `secret` is the passphrase or the recovery code the user typed,
    /// and `None` where there is nothing to type — a new account, or a
    /// device that expects to adopt one. A wrong one is
    /// [`EnrolmentError::WrongSecret`] and says nothing more.
    ///
    /// Without `plain_http_confirmed`, an address that is not `https://`
    /// is [`EnrolmentError::PlainHttpNotConfirmed`] before the device id
    /// is minted or anything is sent (ADR-0044).
    pub async fn enrol(
        &mut self,
        base_url: &str,
        api_key: &str,
        secret: Option<&str>,
        plain_http_confirmed: bool,
    ) -> Result<Enrolled, EnrolmentError> {
        let base_url = trimmed(base_url);
        confirmed_where_needed(&base_url, plain_http_confirmed)?;
        let device = device_id(&mut self.storage)?;
        let session = self.session(&base_url, api_key, &device).await?;
        let keyring = self.keyring_for(&base_url, &session, secret).await?;
        self.bind(&base_url, &session, &keyring, &device).await?;
        Ok(Enrolled {
            account_id: session.account_id,
            device_id: device,
        })
    }

    /// Puts back key material the server lost, from this device's own
    /// keyring, and enrols on the repaired account.
    ///
    /// The recovery code lives inside the keyring, so the whole document
    /// is rebuilt with nothing asked of the user — and it carries the
    /// recovery wrap alone: a passphrase wrap is sealed under a secret
    /// only the user has and is deliberately not invented
    /// (`doc/recovery.md`).
    ///
    /// Without `plain_http_confirmed`, an address that is not `https://`
    /// is [`EnrolmentError::PlainHttpNotConfirmed`] before the secret
    /// store is read or anything is sent (ADR-0044).
    pub async fn restore_keys(
        &mut self,
        base_url: &str,
        api_key: &str,
        plain_http_confirmed: bool,
    ) -> Result<Enrolled, EnrolmentError> {
        let base_url = trimmed(base_url);
        confirmed_where_needed(&base_url, plain_http_confirmed)?;
        let keyring = self
            .held()
            .await?
            .keyring
            .ok_or(EnrolmentError::KeyringNotHeld)?;
        let device = device_id(&mut self.storage)?;
        let session = self.session(&base_url, api_key, &device).await?;
        let material = vault::material_for(&keyring)
            .map_err(|_| EnrolmentError::KeysUnusable)?;
        let answer = self
            .write_material(
                &base_url,
                &session,
                RESTORE_KEY_MATERIAL_PATH,
                &material,
            )
            .await?;
        // A device that put the same keyring back a moment earlier is
        // not a failure: the account holds its keys either way.
        if let Err(refusal) = answer
            && !refusal.is(409, KEY_MATERIAL_EXISTS)
        {
            return Err(self.refused(refusal));
        }
        self.bind(&base_url, &session, &keyring, &device).await?;
        Ok(Enrolled {
            account_id: session.account_id,
            device_id: device,
        })
    }

    /// Signs this device out: every secret-store entry gone — the two
    /// keys and the kept server address — and every table emptied, so
    /// nothing a later launch reads can open the account.
    ///
    /// This is not a revocation. The server is not told and the row it
    /// listed stays on the account. The device id goes with the tables,
    /// so enrolling again arrives as a device no server has seen: an id
    /// held across a sign-out is one a server could find on two accounts
    /// and read as one person.
    pub async fn sign_out(&mut self) -> Result<(), EnrolmentError> {
        self.secrets.remove(KEYRING_ENTRY).await?;
        self.secrets.remove(DEVICE_TOKEN_ENTRY).await?;
        self.secrets.remove(SERVER_BASE_URL_ENTRY).await?;
        self.storage.clear_account_data()?;
        Ok(())
    }

    /// Hands the database back, for a shell that is not opening the
    /// account after all.
    pub fn into_storage(self) -> Storage {
        self.storage
    }

    /// Trades the API key for this device's token.
    async fn session(
        &self,
        base_url: &str,
        api_key: &str,
        device: &str,
    ) -> Result<Session, EnrolmentError> {
        let body = EnrolBody {
            api_key,
            device_id: device,
        };
        let answer = self
            .post(base_url, ENROL_PATH, None, encoded(&body)?)
            .await?
            .map_err(|refusal| match refusal.status {
                401 => EnrolmentError::InvalidApiKey,
                _ => EnrolmentError::unexpected(ENROL_PATH, refusal.status),
            })?;
        read(&answer, ENROL_PATH)
    }

    /// The account's keyring: the one the server holds opened with what
    /// this device can open it with, or a new one this device adopts the
    /// account with.
    async fn keyring_for(
        &self,
        base_url: &str,
        session: &Session,
        secret: Option<&str>,
    ) -> Result<Keyring, EnrolmentError> {
        let held = self.held().await?;
        match self.material(base_url, session).await? {
            Some(material) => open_stored(&material, &held, secret),
            None => self.adopt(base_url, session, held, secret).await,
        }
    }

    /// The account's key material, `None` where it has none: either an
    /// account nobody has adopted, or one whose keys a server lost.
    async fn material(
        &self,
        base_url: &str,
        session: &Session,
    ) -> Result<Option<KeyMaterial>, EnrolmentError> {
        let answer = self
            .get(base_url, KEY_MATERIAL_PATH, Some(session.token.reveal()))
            .await?;
        let body = match answer {
            Ok(body) => body,
            Err(refusal) if refusal.is(404, NO_KEY_MATERIAL) => {
                return Ok(None);
            }
            Err(refusal) => return Err(self.refused(refusal)),
        };
        let held: KeyMaterialBody = read(&body, KEY_MATERIAL_PATH)?;
        Ok(Some(decode_material(&held.material_json)?))
    }

    /// Gives an account with no keys the ones it will keep.
    ///
    /// **The keyring is in the secret store before the server is told
    /// about it.** The recovery code inside it is the only thing that
    /// opens the material being uploaded, so a keyring the store never
    /// took is one no device could ever have — and an upload nobody can
    /// unlock is an account that is gone.
    ///
    /// The three answers are three different situations: stored, another
    /// device stored first, or an account that has written and must be
    /// repaired rather than adopted (`doc/encryption.md`).
    async fn adopt(
        &self,
        base_url: &str,
        session: &Session,
        held: Held,
        secret: Option<&str>,
    ) -> Result<Keyring, EnrolmentError> {
        let (keyring, material) =
            vault::create().map_err(|_| EnrolmentError::KeysUnusable)?;
        self.hold(&keyring).await?;
        let answer = self
            .write_material(base_url, session, KEY_MATERIAL_PATH, &material)
            .await?;
        let refusal = match answer {
            Ok(_) => return Ok(keyring),
            Err(refusal) => refusal,
        };
        if refusal.is(409, KEY_MATERIAL_EXISTS) {
            return self
                .open_what_the_winner_stored(
                    base_url, session, keyring, held, secret,
                )
                .await;
        }
        // The server refused outright, so it took nothing this device
        // generated and the store goes back to what it was holding.
        let error = match refusal.is(409, ACCOUNT_HAS_RECORDS) {
            true => EnrolmentError::AccountHasRecords,
            false => self.refused(refusal),
        };
        self.put_back(held).await?;
        Err(error)
    }

    /// The account had keys by the time this device's adoption arrived.
    ///
    /// The keyring just generated is tried first, because its recovery
    /// code opens exactly one document: the one this device uploaded
    /// itself. That is what makes an upload whose answer was lost
    /// harmless. Otherwise the secret the user typed opens the winner's,
    /// and with no secret there is nothing left to try.
    ///
    /// The store keeps the generated keyring until the material on the
    /// server is known not to be this device's: while that is unread —
    /// a device offline between the refusal and the re-read — it is
    /// still the only thing that could open what was uploaded.
    async fn open_what_the_winner_stored(
        &self,
        base_url: &str,
        session: &Session,
        generated: Keyring,
        held: Held,
        secret: Option<&str>,
    ) -> Result<Keyring, EnrolmentError> {
        let stored = self.material(base_url, session).await?;
        let opened = match &stored {
            Some(stored) => open_winners(stored, &generated, secret),
            None => Err(EnrolmentError::KeysSetByAnotherDevice),
        };
        match opened {
            Ok(winners) => Ok(winners),
            Err(error) => {
                self.put_back(held).await?;
                Err(error)
            }
        }
    }

    /// Writes key material at whichever route says what it means: the
    /// adoption's, or the repair's. What a refusal means is the caller's,
    /// because the two routes are refused for different reasons.
    async fn write_material(
        &self,
        base_url: &str,
        session: &Session,
        path: &str,
        material: &KeyMaterial,
    ) -> Result<api::Answer, EnrolmentError> {
        let document = material
            .encode()
            .map_err(|_| EnrolmentError::KeysUnusable)?;
        let body = KeyMaterialDocument {
            material_json: &document,
        };
        let token = session.token.reveal();
        self.post(base_url, path, Some(token), encoded(&body)?)
            .await
    }

    /// Binds this database and this device's secret store to the account
    /// the keyring opens.
    ///
    /// **A device coming back to the account it already holds keeps its
    /// records**, unsynced edits included, and reads the log again from
    /// the start; anything else is a different account, whose records
    /// these tables must not be mixed with — and whose name for this
    /// device they must not carry either, so the clear takes `device`
    /// with them.
    ///
    /// **A database bound to nothing keeps the id this enrolment
    /// presented**, which was minted for it a moment ago and is what
    /// the account being joined lists this device as. The clear there is
    /// over whatever an interrupted enrolment left behind.
    ///
    /// Which account this is can only be read off the keyring, and the
    /// keyring needs the session, so a move is learned about after its
    /// id has gone out: the account joined lists the one the previous
    /// account knows, and the fresh id is the next enrolment's.
    ///
    /// **The token is written last**, after the keyring it belongs
    /// beside and after the database says which account these tables
    /// are: a token is what makes the device look enrolled, so it is the
    /// last thing to appear and the first to go. The server's address
    /// goes into the secret store just before it, as the copy that
    /// outlives the database ([`start_over`]).
    async fn bind(
        &mut self,
        base_url: &str,
        session: &Session,
        keyring: &Keyring,
        device: &str,
    ) -> Result<(), EnrolmentError> {
        let account = settings_id(&keyring.id_key)
            .map_err(|_| EnrolmentError::KeysUnusable)?;
        self.hold(keyring).await?;
        match account_settings_id(&self.storage)?.as_deref() {
            Some(bound) if bound == account => {
                keepclone_sync::rejoin(self.storage.inner_mut())
                    .map_err(|error| EnrolmentError::Sync(error.to_string()))?;
            }
            Some(_) => self.storage.clear_account_data()?,
            None => {
                self.storage.clear_account_data()?;
                set_device_id(&mut self.storage, device)?;
            }
        }
        set_account_settings_id(&mut self.storage, &account)?;
        set_server_base_url(&mut self.storage, base_url)?;
        self.secrets.write(SERVER_BASE_URL_ENTRY, base_url).await?;
        self.secrets
            .write(DEVICE_TOKEN_ENTRY, session.token.reveal())
            .await?;
        Ok(())
    }

    /// What the secret store holds before an enrolment writes to it. A
    /// document that does not decode is no keyring: it opens nothing, so
    /// there is nothing to keep or put back.
    async fn held(&self) -> Result<Held, EnrolmentError> {
        let keyring = match self.secrets.read(KEYRING_ENTRY).await? {
            Some(document) => decode(&Zeroizing::new(document)).ok(),
            None => None,
        };
        let token = self.secrets.read(DEVICE_TOKEN_ENTRY).await?;
        Ok(Held {
            keyring,
            token: token.map(SecretString::from),
        })
    }

    /// Makes `keyring` the one this device holds, taking the token away
    /// first: between the two writes the device holds keys and no
    /// session, which is a state it survives — a token beside a keyring
    /// of another account is not.
    async fn hold(&self, keyring: &Keyring) -> Result<(), EnrolmentError> {
        let document = encode(keyring)?;
        self.secrets.remove(DEVICE_TOKEN_ENTRY).await?;
        self.secrets.write(KEYRING_ENTRY, &document).await?;
        Ok(())
    }

    /// Puts the store back the way `held` found it, after a refusal that
    /// proves the server took nothing this device generated.
    async fn put_back(&self, held: Held) -> Result<(), EnrolmentError> {
        match &held.keyring {
            Some(keyring) => self.hold(keyring).await?,
            None => self.secrets.remove(KEYRING_ENTRY).await?,
        }
        if let Some(token) = &held.token {
            self.secrets
                .write(DEVICE_TOKEN_ENTRY, token.reveal())
                .await?;
        }
        Ok(())
    }

    async fn get(
        &self,
        base_url: &str,
        path: &str,
        token: Option<&str>,
    ) -> Result<api::Answer, EnrolmentError> {
        Ok(
            call(&self.http, base_url, Method::Get, path, token, Vec::new())
                .await?,
        )
    }

    async fn post(
        &self,
        base_url: &str,
        path: &str,
        token: Option<&str>,
        body: Vec<u8>,
    ) -> Result<api::Answer, EnrolmentError> {
        Ok(call(&self.http, base_url, Method::Post, path, token, body).await?)
    }

    /// A refusal on a call that carries the device's token: 401 is the
    /// session and everything else is the endpoint's own.
    fn refused(&self, refusal: api::Refusal) -> EnrolmentError {
        match refusal.status {
            401 => EnrolmentError::SignedOut,
            status => EnrolmentError::Refused {
                status,
                error: refusal.error,
            },
        }
    }
}

/// The account opened, and how its first sync went.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub struct OpenedAccount<H: Http, C: crate::Clock + Clone + 'static> {
    pub account: crate::Account<H, C>,
    /// The bootstrap that ran as it opened. Offline is one of these, not
    /// a failure: the account is open and holds what it already had.
    pub bootstrap: crate::account_api::PassOutcome,
}

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
impl<H: Http, S: SecureStore> Enrolment<H, S> {
    /// Opens the account this device is enrolled on and bootstraps it,
    /// over the same port and database the enrolment used.
    ///
    /// Native only, because the `Account` behind it is: the browser's
    /// side of the account arrives with the shell that has a caller for
    /// it.
    pub async fn open_account<C: crate::Clock + Clone + 'static>(
        self,
        app_version: &str,
        clock: C,
    ) -> Result<OpenedAccount<H, C>, EnrolmentError> {
        self.open_account_or_back(app_version, clock)
            .await
            .map_err(|refused| refused.1)
    }

    /// As [`Enrolment::open_account`], handing the database back with
    /// the error whichever step refused, so the caller still holds it.
    ///
    /// Nothing is given up before the reads that need no ownership — both
    /// secret-store entries and the server's address — have answered. A
    /// first sync that ends in an error closes the account it opened
    /// again: `Open` is refused, and the database comes back with the
    /// refusal.
    pub(crate) async fn open_account_or_back<
        C: crate::Clock + Clone + 'static,
    >(
        self,
        app_version: &str,
        clock: C,
    ) -> Result<OpenedAccount<H, C>, Box<(Storage, EnrolmentError)>> {
        let (keyring, server) = match self.opening_reads(app_version).await {
            Ok(read) => read,
            Err(error) => return Err(Box::new((self.storage, error))),
        };
        let mut account = crate::Account::open_or_back(
            self.storage,
            &keyring,
            server,
            self.http,
            clock,
        )
        .map_err(|refused| {
            let (storage, error) = *refused;
            Box::new((storage, EnrolmentError::Sync(error.to_string())))
        })?;
        match account.bootstrap().await {
            Ok(bootstrap) => Ok(OpenedAccount { account, bootstrap }),
            Err(error) => Err(Box::new((
                account.close(),
                EnrolmentError::Sync(error.to_string()),
            ))),
        }
    }

    /// The keyring and where the account's server is, read without
    /// giving anything up.
    async fn opening_reads(
        &self,
        app_version: &str,
    ) -> Result<(Zeroizing<String>, crate::ServerConfig), EnrolmentError> {
        let keyring = self
            .secrets
            .read(KEYRING_ENTRY)
            .await?
            .ok_or(EnrolmentError::KeyringNotHeld)?;
        let token = self
            .secrets
            .read(DEVICE_TOKEN_ENTRY)
            .await?
            .ok_or(EnrolmentError::NotEnrolled)?;
        let base_url = crate::device::server_base_url(&self.storage)?
            .ok_or(EnrolmentError::NotEnrolled)?;
        let server = crate::ServerConfig {
            base_url,
            token: token.into(),
            app_version: app_version.to_owned(),
        };
        Ok((Zeroizing::new(keyring), server))
    }

    /// Over `storage` as it is, without migrating it: for the session
    /// taking a database back from an account or from a refused open,
    /// which [`Enrolment::new`] or the engine migrated already. A step
    /// that could fail there would drop the database and leave the
    /// session holding nothing.
    pub(crate) fn over_migrated(storage: Storage, http: H, secrets: S) -> Self {
        Self {
            storage,
            http,
            secrets,
        }
    }
}

/// Replaces a database this device cannot open with a new one bound to
/// the same account, before any session exists: what a shell offers a
/// person whose notes will not open (`doc/recovery.md`).
///
/// **Only the database goes.** The database at `location` and its side
/// files are removed, and every secret-store entry stays. The new
/// database is bound from what stayed — the account the kept keyring
/// opens and the address [`SERVER_BASE_URL_ENTRY`] kept — so the next
/// `Start` settles where the keys say, `Enrolled` where the token is
/// there too, and the `Open` after it downloads everything that reached
/// the server. What is lost is what never did.
///
/// **The entries are read before anything is removed**: a secret store
/// that refuses or is not there yet answers
/// [`StartOverError::SecureStore`] with the database where it was. A
/// keyring that does not decode or an address that was never kept binds
/// nothing: the files go all the same, and the next `Start` settles
/// `NoAccount` with no cause. Each step is safe to repeat, so a call
/// that failed part way is answered by calling it again.
///
/// The caller holds no connection to the database while this runs.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub async fn start_over<S: SecureStore>(
    location: &str,
    secrets: &S,
) -> Result<(), StartOverError> {
    let kept = kept_binding(secrets).await?;
    Storage::remove(location)?;
    let Some((account, base_url)) = kept else {
        return Ok(());
    };
    let mut storage = Storage::open(location)?;
    storage.migrate()?;
    // The address first: the settings id is what makes a database bound,
    // so a write cut off between the two leaves one bound to nothing.
    set_server_base_url(&mut storage, &base_url)?;
    set_account_settings_id(&mut storage, &account)?;
    storage.close()?;
    Ok(())
}

/// The account's settings id, from the kept keyring, and the kept
/// address; `None` where either is missing or the keyring does not
/// decode.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
async fn kept_binding<S: SecureStore>(
    secrets: &S,
) -> Result<Option<(String, String)>, SecureStoreError> {
    let keyring = secrets.read(KEYRING_ENTRY).await?.map(Zeroizing::new);
    let base_url = secrets.read(SERVER_BASE_URL_ENTRY).await?;
    let account = keyring
        .as_deref()
        .and_then(|document| decode(document).ok())
        .and_then(|keyring| settings_id(&keyring.id_key).ok());
    Ok(account.zip(base_url))
}

/// Why [`start_over`] stopped.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
#[derive(Debug, thiserror::Error)]
pub enum StartOverError {
    /// The secret store would not answer its reads, so nothing was
    /// removed.
    #[error(transparent)]
    SecureStore(#[from] SecureStoreError),
    /// A file would not go, or the new database would not be written.
    /// What was done stays done; calling again finishes it.
    #[error(transparent)]
    Storage(#[from] StorageError),
}

/// What the server at `base_url` says about itself, over the port
/// alone.
///
/// It is the one call that needs no credentials, no database and no
/// secret store — and no API version header, so an app below the
/// server's floor can still read why (ADR-0029). Free of the
/// [`Enrolment`] for the caller that holds an open account instead of
/// one, and would otherwise have to give its database up to ask.
pub(crate) async fn server_info_over<H: Http>(
    http: &H,
    base_url: &str,
) -> Result<ServerInfo, EnrolmentError> {
    let answer = call(
        http,
        &trimmed(base_url),
        Method::Get,
        SERVER_INFO_PATH,
        None,
        Vec::new(),
    )
    .await?
    .map_err(|_| EnrolmentError::NotAKeepcloneServer)?;
    let info: ServerInfo = read(&answer, SERVER_INFO_PATH)?;
    if info.service != SERVICE {
        return Err(EnrolmentError::NotAKeepcloneServer);
    }
    Ok(info)
}

/// Creates an account and returns the only copy of its first API key,
/// over the port alone. Nothing is prompted for and no key material
/// exists yet: the enrolment that follows adopts the account. Gated on
/// `plain_http_confirmed` as [`Enrolment::create_account`] is.
pub(crate) async fn create_account_over<H: Http>(
    http: &H,
    base_url: &str,
    plain_http_confirmed: bool,
) -> Result<CreatedAccount, EnrolmentError> {
    let base_url = trimmed(base_url);
    confirmed_where_needed(&base_url, plain_http_confirmed)?;
    let answer = call(
        http,
        &base_url,
        Method::Post,
        ACCOUNTS_PATH,
        None,
        Vec::new(),
    )
    .await?
    .map_err(|refusal| match refusal.status {
        403 => EnrolmentError::RegistrationClosed,
        _ => EnrolmentError::unexpected(ACCOUNTS_PATH, refusal.status),
    })?;
    read(&answer, ACCOUNTS_PATH)
}

/// The gate every command that sends or receives a credential passes
/// first, before it reads or writes anything (ADR-0044): an `https://`
/// address goes through, and any other only with the person's
/// confirmation. Nothing keeps the confirmation; the saved address's
/// scheme already says whether the link is encrypted.
fn confirmed_where_needed(
    base_url: &str,
    plain_http_confirmed: bool,
) -> Result<(), EnrolmentError> {
    if may_carry_a_credential(base_url, plain_http_confirmed) {
        Ok(())
    } else {
        Err(EnrolmentError::PlainHttpNotConfirmed)
    }
}

/// What the secret store held when an enrolment started writing to it.
struct Held {
    keyring: Option<Keyring>,
    token: Option<SecretString>,
}

/// Opens the material the server holds, with the keyring this device
/// already holds where that is what the material is, and otherwise with
/// the secret the user typed.
///
/// Trying what is held first is what makes a retry converge: a device
/// whose adoption landed but whose secret store or database never
/// finished the enrolment has no secret to type — the recovery code it
/// would type is inside the keyring it is holding.
fn open_stored(
    material: &KeyMaterial,
    held: &Held,
    secret: Option<&str>,
) -> Result<Keyring, EnrolmentError> {
    if let Some(keyring) = &held.keyring
        && let Ok(same) = vault::unlock(material, &keyring.recovery_code)
    {
        return Ok(same);
    }
    open(material, secret)
}

/// The material another device stored, opened with the keyring this one
/// generated — an upload whose answer was lost — or with the secret the
/// user typed.
fn open_winners(
    stored: &KeyMaterial,
    generated: &Keyring,
    secret: Option<&str>,
) -> Result<Keyring, EnrolmentError> {
    if let Ok(mine) = vault::unlock(stored, &generated.recovery_code) {
        return Ok(mine);
    }
    match secret {
        Some(secret) => open(stored, Some(secret)),
        None => Err(EnrolmentError::KeysSetByAnotherDevice),
    }
}

/// Opens key material with the secret the user typed.
fn open(
    material: &KeyMaterial,
    secret: Option<&str>,
) -> Result<Keyring, EnrolmentError> {
    let secret = secret.ok_or(EnrolmentError::SecretRequired)?;
    vault::unlock(material, secret).map_err(|error| match error {
        UnlockFailure::NoWrapOpens => EnrolmentError::WrongSecret,
        _ => EnrolmentError::KeysUnusable,
    })
}

fn decode(document: &str) -> Result<Keyring, EnrolmentError> {
    Keyring::decode(document.as_bytes())
        .map_err(|_| EnrolmentError::KeysUnusable)
}

fn encode(keyring: &Keyring) -> Result<Zeroizing<String>, EnrolmentError> {
    let bytes = Zeroizing::new(
        keyring.encode().map_err(|_| EnrolmentError::KeysUnusable)?,
    );
    let document = String::from_utf8(bytes.to_vec())
        .map_err(|_| EnrolmentError::KeysUnusable)?;
    Ok(Zeroizing::new(document))
}

fn decode_material(document: &str) -> Result<KeyMaterial, EnrolmentError> {
    KeyMaterial::decode(document).map_err(|_| EnrolmentError::KeysUnusable)
}

fn encoded<T: serde::Serialize>(body: &T) -> Result<Vec<u8>, EnrolmentError> {
    serde_json::to_vec(body).map_err(|_| EnrolmentError::KeysUnusable)
}

/// Reads an answer as what the endpoint promises.
fn read<T: serde::de::DeserializeOwned>(
    body: &[u8],
    path: &str,
) -> Result<T, EnrolmentError> {
    parse(body).ok_or_else(|| EnrolmentError::NotUnderstood {
        path: path.to_owned(),
    })
}

/// What `POST /auth/enrol` takes.
#[derive(serde::Serialize)]
struct EnrolBody<'a> {
    api_key: &'a str,
    device_id: &'a str,
}

/// A base URL the way the rest of the core joins paths onto it.
fn trimmed(base_url: &str) -> String {
    base_url.trim_end_matches('/').to_owned()
}

/// Everything that can stop a device getting onto an account.
///
/// Each variant is a different thing to tell the person in front of the
/// shell; the message beside it is what they read.
#[derive(Debug, thiserror::Error)]
pub enum EnrolmentError {
    /// Offline, or nothing listening there. An expected state.
    #[error("that server could not be reached")]
    Unreachable,
    #[error("that server is not answering right now ({status})")]
    ServerUnavailable { status: u16 },
    /// This build is below the server's floor, which no retry fixes.
    #[error(
        "this app is too old for that server, \
             which needs version {min_api_version}"
    )]
    UpgradeRequired { min_api_version: u32 },
    #[error("that address did not answer as a keepclone server")]
    NotAKeepcloneServer,
    /// A credential would have gone to an address that is not
    /// `https://`, and the person did not confirm it (ADR-0044).
    /// Nothing was sent.
    #[error(
        "that address is not https://, and sending a key to it \
             was not confirmed"
    )]
    PlainHttpNotConfirmed,
    #[error("that server is not creating new accounts")]
    RegistrationClosed,
    #[error("that key is not one this server knows")]
    InvalidApiKey,
    /// The token this device holds is not accepted any more.
    #[error("this device is signed out of the account")]
    SignedOut,
    /// The account has keys and nothing was typed to open them with.
    #[error("this account needs its passphrase or its recovery code")]
    SecretRequired,
    /// Says nothing more, on purpose: on this path the answer is always
    /// the same one, and telling a bad secret from a bad document would
    /// only help someone guessing.
    #[error("that does not open this account")]
    WrongSecret,
    /// Another device adopted the account in the moment this one tried,
    /// and nothing this device holds opens what it stored.
    #[error("another device set this account's keys up first")]
    KeysSetByAnotherDevice,
    /// The account has records and no keys: fresh keys would strand
    /// everything stored, so a device still holding the keyring has to
    /// put it back instead.
    #[error(
        "this account's keys are missing and its records are not; \
             a device that still has them has to put them back"
    )]
    AccountHasRecords,
    /// The repair was asked of a device that holds no keyring.
    #[error("this device does not hold the account's keyring")]
    KeyringNotHeld,
    /// A command that needs a session ran on a device with none.
    #[error("this device is not enrolled on an account")]
    NotEnrolled,
    /// Key material that cannot be built, read or written — a document
    /// the server handed back malformed, or a platform that would not
    /// give out randomness.
    #[error("this account's keys could not be read")]
    KeysUnusable,
    /// A refusal this command has no better name for, kept with what the
    /// server said so a bug report carries it.
    #[error("the server refused: {status} {error}")]
    Refused { status: u16, error: String },
    /// An answer that was not the shape the endpoint promises.
    #[error("the server's answer to {path} was not understood")]
    NotUnderstood { path: String },
    #[error(transparent)]
    SecureStore(#[from] SecureStoreError),
    #[error(transparent)]
    Storage(#[from] StorageError),
    #[error(transparent)]
    Device(#[from] DeviceError),
    #[error("the account's own tables refused: {0}")]
    Sync(String),
}

impl From<Wire> for EnrolmentError {
    fn from(wire: Wire) -> Self {
        match wire {
            Wire::Unreachable => Self::Unreachable,
            Wire::ServerUnavailable { status } => {
                Self::ServerUnavailable { status }
            }
            Wire::UpgradeRequired { min_api_version } => {
                Self::UpgradeRequired { min_api_version }
            }
        }
    }
}

impl EnrolmentError {
    fn unexpected(path: &str, status: u16) -> Self {
        Self::Refused {
            status,
            error: format!("unexpected answer to {path}"),
        }
    }
}
