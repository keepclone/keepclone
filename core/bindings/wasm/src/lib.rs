//! The core for a browser, through `wasm-bindgen`: the facade's surface,
//! function for function, with bytes as `Uint8Array` and errors as
//! JavaScript `Error`s carrying the facade's message. Nothing behind the
//! facade is reachable from here.
//!
//! The module is meant to be loaded in a dedicated worker: storage rests
//! on OPFS synchronous access handles, which a page's main thread does
//! not have (ADR-0038 r5). Built by `wasm-pack build bindings/wasm
//! --release --target web` from `core/`; `check/` beside it is the page
//! that drives the result in a real browser.

use wasm_bindgen::prelude::*;

#[wasm_bindgen]
pub fn version() -> String {
    keepclone_core::version().to_owned()
}

/// The keyring document for the account, or an `Error` whose message
/// says only that the secret did not open it.
#[wasm_bindgen]
pub fn unlock(material_json: &str, secret: &str) -> Result<String, JsError> {
    Ok(keepclone_core::unlock(material_json, secret)?)
}

#[wasm_bindgen(js_name = stretchPassphrase)]
pub fn stretch_passphrase(
    passphrase: &str,
    salt: &[u8],
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Vec<u8>, JsError> {
    Ok(keepclone_core::stretch_passphrase(
        passphrase,
        salt,
        memory_kib,
        iterations,
        parallelism,
    )?)
}

#[wasm_bindgen(js_name = deriveFromHighEntropy)]
pub fn derive_from_high_entropy(
    secret: &str,
    info: &str,
) -> Result<Vec<u8>, JsError> {
    Ok(keepclone_core::derive_from_high_entropy(secret, info)?)
}

/// `salt` may be `undefined`, which is the RFC's HashLen zero bytes.
#[wasm_bindgen(js_name = hkdfSha256)]
pub fn hkdf_sha256(
    input_key_material: &[u8],
    salt: Option<Vec<u8>>,
    info: &[u8],
    length: usize,
) -> Result<Vec<u8>, JsError> {
    Ok(keepclone_core::hkdf_sha256(
        input_key_material,
        salt.as_deref(),
        info,
        length,
    )?)
}

/// A nonce and the ciphertext it belongs to, tag appended.
#[wasm_bindgen(getter_with_clone)]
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

#[wasm_bindgen]
pub fn seal(
    key: &[u8],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<Sealed, JsError> {
    Ok(keepclone_core::seal(key, plaintext, aad)?.into())
}

/// For a vector, which records the nonce the reference drew; a shell
/// seals with [`seal`].
#[wasm_bindgen(js_name = sealWithNonce)]
pub fn seal_with_nonce(
    key: &[u8],
    nonce: &[u8],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<Sealed, JsError> {
    Ok(keepclone_core::seal_with_nonce(key, nonce, plaintext, aad)?.into())
}

#[wasm_bindgen]
pub fn open(
    key: &[u8],
    nonce: &[u8],
    ciphertext: &[u8],
    aad: &[u8],
) -> Result<Vec<u8>, JsError> {
    Ok(keepclone_core::open(key, nonce, ciphertext, aad)?)
}

#[wasm_bindgen(getter_with_clone)]
pub struct IdentityKeyPair {
    #[wasm_bindgen(js_name = privateKey)]
    pub private_key: Vec<u8>,
    #[wasm_bindgen(js_name = publicKey)]
    pub public_key: Vec<u8>,
}

#[wasm_bindgen(js_name = newIdentityKeyPair)]
pub fn new_identity_key_pair() -> Result<IdentityKeyPair, JsError> {
    let pair = keepclone_core::new_identity_key_pair()?;
    Ok(IdentityKeyPair {
        private_key: pair.private_key,
        public_key: pair.public_key,
    })
}

#[wasm_bindgen(js_name = publicKeyOf)]
pub fn public_key_of(private_key: &[u8]) -> Result<Vec<u8>, JsError> {
    Ok(keepclone_core::public_key_of(private_key)?)
}

#[wasm_bindgen(js_name = settingsId)]
pub fn settings_id(id_key: &[u8]) -> Result<String, JsError> {
    Ok(keepclone_core::settings_id(id_key)?)
}

/// One open database in the origin private file system.
#[wasm_bindgen]
pub struct Storage(keepclone_core::Storage);

/// Installs the OPFS VFS in this worker if it is not yet, then opens
/// `location` inside it. Async because acquiring the file handles is;
/// rejects outside a dedicated worker.
#[wasm_bindgen(js_name = openStorage)]
pub async fn open_storage(location: &str) -> Result<Storage, JsError> {
    #[cfg(all(target_family = "wasm", target_os = "unknown"))]
    keepclone_core::install_web_storage().await?;
    Ok(Storage(keepclone_core::Storage::open(location)?))
}

#[wasm_bindgen]
impl Storage {
    /// The SQLite VFS this build opens on.
    #[wasm_bindgen(js_name = vfsName)]
    pub fn vfs_name() -> String {
        keepclone_core::Storage::vfs_name().to_owned()
    }

    /// Brings the schema to the version this build knows; returns it.
    pub fn migrate(&mut self) -> Result<u32, JsError> {
        Ok(self.0.migrate()?)
    }

    #[wasm_bindgen(js_name = schemaVersion)]
    pub fn schema_version(&self) -> Result<u32, JsError> {
        Ok(self.0.schema_version()?)
    }

    /// `undefined` when the key was never set.
    #[wasm_bindgen(js_name = metaGet)]
    pub fn meta_get(&self, key: &str) -> Result<Option<String>, JsError> {
        Ok(self.0.meta_get(key)?)
    }

    #[wasm_bindgen(js_name = metaSet)]
    pub fn meta_set(&mut self, key: &str, value: &str) -> Result<(), JsError> {
        Ok(self.0.meta_set(key, value)?)
    }

    /// Empties the write-ahead log into the database, which is what a
    /// sync pass does on this file (`doc/architecture/storage.md`).
    /// Answers whether the log was emptied or something was still
    /// reading it. Exposed so the browser check can time it here, where
    /// the file system is the one that differs.
    pub fn checkpoint(&mut self) -> Result<bool, JsError> {
        Ok(self.0.checkpoint()?)
    }

    /// Closes the file and frees the handle; the JavaScript object is
    /// unusable afterwards.
    pub fn close(self) -> Result<(), JsError> {
        Ok(self.0.close()?)
    }
}
