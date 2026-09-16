//! What the generator reads: the facade's surface, function for function,
//! with bytes as `Vec<u8>` (a `Uint8List` in Dart) and each facade error
//! as an enum the Dart side gets as an exception class. The names are the
//! facade's, so a vector that fails through this binding names the same
//! primitive it would name through the wasm one.
//!
//! Every function is asynchronous on the Dart side, the generator's
//! default: the settled-cost unlock holds a thread for a good part of a
//! second, and a shell must never hold its UI thread for that.

use std::sync::{Mutex, MutexGuard};

use flutter_rust_bridge::frb;

/// The core's own version, for a shell to show and a log to name.
pub fn version() -> String {
    keepclone_core::version().to_owned()
}

/// The keyring document for the account, or [`UnlockError::WrongSecret`],
/// which says no more than that.
pub fn unlock(
    material_json: String,
    secret: String,
) -> Result<String, UnlockError> {
    Ok(keepclone_core::unlock(&material_json, &secret)?)
}

/// Argon2id at the given cost, for a shell to time an unlock on the
/// platform it runs on.
pub fn stretch_passphrase(
    passphrase: String,
    salt: Vec<u8>,
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Vec<u8>, StretchError> {
    Ok(keepclone_core::stretch_passphrase(
        &passphrase,
        &salt,
        memory_kib,
        iterations,
        parallelism,
    )?)
}

pub fn derive_from_high_entropy(
    secret: String,
    info: String,
) -> Result<Vec<u8>, CryptoError> {
    Ok(keepclone_core::derive_from_high_entropy(&secret, &info)?)
}

/// An absent `salt` is the RFC's HashLen zero bytes.
pub fn hkdf_sha256(
    input_key_material: Vec<u8>,
    salt: Option<Vec<u8>>,
    info: Vec<u8>,
    length: u32,
) -> Result<Vec<u8>, CryptoError> {
    Ok(keepclone_core::hkdf_sha256(
        &input_key_material,
        salt.as_deref(),
        &info,
        length as usize,
    )?)
}

/// A nonce and the ciphertext it belongs to, tag appended.
pub struct Sealed {
    pub nonce: Vec<u8>,
    pub ciphertext: Vec<u8>,
}

impl From<keepclone_core::Sealed> for Sealed {
    fn from(sealed: keepclone_core::Sealed) -> Self {
        Self {
            nonce: sealed.nonce,
            ciphertext: sealed.ciphertext,
        }
    }
}

pub fn seal(
    key: Vec<u8>,
    plaintext: Vec<u8>,
    aad: Vec<u8>,
) -> Result<Sealed, CryptoError> {
    Ok(keepclone_core::seal(&key, &plaintext, &aad)?.into())
}

/// For a vector, which records the nonce the reference drew; a shell
/// seals with [`seal`].
pub fn seal_with_nonce(
    key: Vec<u8>,
    nonce: Vec<u8>,
    plaintext: Vec<u8>,
    aad: Vec<u8>,
) -> Result<Sealed, CryptoError> {
    Ok(keepclone_core::seal_with_nonce(&key, &nonce, &plaintext, &aad)?.into())
}

pub fn open(
    key: Vec<u8>,
    nonce: Vec<u8>,
    ciphertext: Vec<u8>,
    aad: Vec<u8>,
) -> Result<Vec<u8>, CryptoError> {
    Ok(keepclone_core::open(&key, &nonce, &ciphertext, &aad)?)
}

pub struct IdentityKeyPair {
    pub private_key: Vec<u8>,
    pub public_key: Vec<u8>,
}

pub fn new_identity_key_pair() -> Result<IdentityKeyPair, CryptoError> {
    let pair = keepclone_core::new_identity_key_pair()?;
    Ok(IdentityKeyPair {
        private_key: pair.private_key,
        public_key: pair.public_key,
    })
}

pub fn public_key_of(private_key: Vec<u8>) -> Result<Vec<u8>, CryptoError> {
    Ok(keepclone_core::public_key_of(&private_key)?)
}

pub fn settings_id(id_key: Vec<u8>) -> Result<String, CryptoError> {
    Ok(keepclone_core::settings_id(&id_key)?)
}

/// One open database; `location` is a file path on this side of the
/// bridge. Opaque to Dart: a handle with methods, never a value.
///
/// The generator shares an opaque value between threads behind a lock
/// that needs `Sync`, and a SQLite connection is `Send` but not `Sync`
/// (`rusqlite`), so the handle serialises its own calls with a `Mutex`
/// and every method takes `&self`. `close` empties it; a call after that
/// is [`StorageErrorKind::Closed`].
#[frb(opaque)]
pub struct Storage(Mutex<Option<keepclone_core::Storage>>);

impl Storage {
    pub fn open(location: String) -> Result<Storage, StorageError> {
        let inner = keepclone_core::Storage::open(&location)?;
        Ok(Storage(Mutex::new(Some(inner))))
    }

    /// The SQLite VFS this build opens on.
    pub fn vfs_name() -> String {
        keepclone_core::Storage::vfs_name().to_owned()
    }

    /// Brings the schema to the version this build knows; returns it.
    pub fn migrate(&self) -> Result<u32, StorageError> {
        self.with_open(|storage| storage.migrate())
    }

    pub fn schema_version(&self) -> Result<u32, StorageError> {
        self.with_open(|storage| storage.schema_version())
    }

    /// `null` when the key was never set.
    pub fn meta_get(
        &self,
        key: String,
    ) -> Result<Option<String>, StorageError> {
        self.with_open(|storage| storage.meta_get(&key))
    }

    pub fn meta_set(
        &self,
        key: String,
        value: String,
    ) -> Result<(), StorageError> {
        self.with_open(|storage| storage.meta_set(&key, &value))
    }

    /// Closes the file; the handle is unusable afterwards.
    pub fn close(&self) -> Result<(), StorageError> {
        let inner = self.lock()?.take().ok_or_else(StorageError::closed)?;
        Ok(inner.close()?)
    }

    fn with_open<T>(
        &self,
        call: impl FnOnce(
            &mut keepclone_core::Storage,
        ) -> Result<T, keepclone_core::StorageError>,
    ) -> Result<T, StorageError> {
        let mut guard = self.lock()?;
        let storage = guard.as_mut().ok_or_else(StorageError::closed)?;
        Ok(call(storage)?)
    }

    fn lock(
        &self,
    ) -> Result<MutexGuard<'_, Option<keepclone_core::Storage>>, StorageError>
    {
        self.0.lock().map_err(|_| StorageError {
            kind: StorageErrorKind::Database,
            message: "an earlier call panicked while holding the database"
                .to_owned(),
        })
    }
}

/// Why the unlock refused. The `kind` is for the caller's `switch`, the
/// `message` for the person; `WrongSecret` says no more than that, on
/// purpose (`doc/security.md`).
///
/// A struct with a plain enum rather than an enum with fields: the
/// generator turns the latter into `freezed` classes, which would put a
/// second generator and its output into the package.
#[derive(Debug)]
pub struct UnlockError {
    pub kind: UnlockErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnlockErrorKind {
    WrongSecret,
    /// The key material is not the document the specification describes.
    Format,
    /// The passphrase wrap carries a cost argon2id refuses.
    Cost,
}

impl From<keepclone_core::UnlockError> for UnlockError {
    fn from(error: keepclone_core::UnlockError) -> Self {
        use keepclone_core::UnlockError as Inner;
        let kind = match error {
            Inner::WrongSecret => UnlockErrorKind::WrongSecret,
            Inner::Format(_) => UnlockErrorKind::Format,
            Inner::Cost(_) => UnlockErrorKind::Cost,
        };
        Self {
            kind,
            message: error.to_string(),
        }
    }
}

/// Argon2id refused the cost or the salt.
#[derive(Debug)]
pub struct StretchError {
    pub message: String,
}

impl From<keepclone_core::StretchError> for StretchError {
    fn from(error: keepclone_core::StretchError) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

/// Why a primitive did not run; the facade's variants as `kind`, its
/// message — which names the field and the lengths for `WrongLength` —
/// as `message`.
#[derive(Debug)]
pub struct CryptoError {
    pub kind: CryptoErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CryptoErrorKind {
    WrongLength,
    Kdf,
    Random,
    PlaintextTooLong,
    DecryptionFailure,
}

impl From<keepclone_core::CryptoError> for CryptoError {
    fn from(error: keepclone_core::CryptoError) -> Self {
        use keepclone_core::CryptoError as Inner;
        let kind = match error {
            Inner::WrongLength { .. } => CryptoErrorKind::WrongLength,
            Inner::Kdf(_) => CryptoErrorKind::Kdf,
            Inner::Random => CryptoErrorKind::Random,
            Inner::PlaintextTooLong => CryptoErrorKind::PlaintextTooLong,
            Inner::DecryptionFailure => CryptoErrorKind::DecryptionFailure,
        };
        Self {
            kind,
            message: error.to_string(),
        }
    }
}

/// Why the database refused. The browser-only variants of the facade's
/// enum cannot occur on this side of the bridge and fold into `Database`.
#[derive(Debug)]
pub struct StorageError {
    pub kind: StorageErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StorageErrorKind {
    Database,
    /// The file was written by a newer core than this one.
    SchemaAhead,
    /// A call on a handle after its `close`.
    Closed,
}

impl StorageError {
    fn closed() -> Self {
        Self {
            kind: StorageErrorKind::Closed,
            message: "the database handle was closed".to_owned(),
        }
    }
}

impl From<keepclone_core::StorageError> for StorageError {
    fn from(error: keepclone_core::StorageError) -> Self {
        use keepclone_core::StorageError as Inner;
        let kind = match error {
            Inner::SchemaAhead { .. } => StorageErrorKind::SchemaAhead,
            Inner::Database(_) | Inner::VfsNotInstalled | Inner::Vfs(_) => {
                StorageErrorKind::Database
            }
        };
        Self {
            kind,
            message: error.to_string(),
        }
    }
}
