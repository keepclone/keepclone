//! The keyring and the key material that wraps it: the two documents of
//! `doc/encryption.md`, with their JSON forms.

use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::aead::{NONCE_LENGTH, Sealed};
use crate::kdf::PassphraseCost;
use crate::{
    FormatError, KEY_LENGTH, encoding, identity, random, recovery_code,
};

/// One generation of the key that wraps record content keys.
///
/// A list of these exists so rotation stays possible without a format
/// change. Nothing rotates today, and a typical account has exactly one
/// for its whole life (ADR-0020).
#[derive(Clone, Debug, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct Epoch {
    pub number: u32,
    pub key: [u8; KEY_LENGTH],
}

/// The only secret that matters. It never leaves a device unwrapped.
#[derive(Clone, Debug, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct Keyring {
    /// Generated once and **never rotated**: record ids derive from it, so
    /// a new one would move the account's entry point where no device
    /// could find it.
    pub id_key: [u8; KEY_LENGTH],
    pub identity_private_key: [u8; KEY_LENGTH],
    pub identity_public_key: [u8; KEY_LENGTH],
    /// Kept here so any unlocked device can display the recovery kit again.
    pub recovery_code: String,
    pub epochs: Vec<Epoch>,
}

impl Keyring {
    /// Builds a brand new account's keys. Every value is random and drawn
    /// on this device; nothing is asked of the user and nothing fetched.
    pub fn generate() -> Result<Self, crate::RandomFailure> {
        let identity = identity::new_identity_key_pair()?;
        Ok(Self {
            id_key: *random::key()?,
            identity_private_key: *identity.private_key,
            identity_public_key: identity.public_key,
            recovery_code: recovery_code::generate()?,
            epochs: vec![Epoch {
                number: 1,
                key: *random::key()?,
            }],
        })
    }

    /// The epoch new writes use. Newest wins; older ones stay so records
    /// written under them remain readable.
    pub fn active_epoch(&self) -> Option<&Epoch> {
        self.epochs.iter().max_by_key(|epoch| epoch.number)
    }

    pub fn epoch(&self, number: u32) -> Option<&Epoch> {
        self.epochs.iter().find(|epoch| epoch.number == number)
    }

    /// The JSON document, as bytes, which is what gets sealed.
    pub fn encode(&self) -> Result<Vec<u8>, FormatError> {
        Ok(serde_json::to_vec(&KeyringJson::from(self))?)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, FormatError> {
        serde_json::from_slice::<KeyringJson>(bytes)?.try_into()
    }
}

#[derive(Serialize, Deserialize)]
struct KeyringJson {
    v: u32,
    id_key: String,
    identity_private_key: String,
    identity_public_key: String,
    recovery_code: String,
    epochs: Vec<EpochJson>,
}

#[derive(Serialize, Deserialize)]
struct EpochJson {
    epoch: u32,
    key: String,
}

impl From<&Keyring> for KeyringJson {
    fn from(keyring: &Keyring) -> Self {
        Self {
            v: 1,
            id_key: encoding::encode(&keyring.id_key),
            identity_private_key: encoding::encode(
                &keyring.identity_private_key,
            ),
            identity_public_key: encoding::encode(&keyring.identity_public_key),
            recovery_code: keyring.recovery_code.clone(),
            epochs: keyring
                .epochs
                .iter()
                .map(|epoch| EpochJson {
                    epoch: epoch.number,
                    key: encoding::encode(&epoch.key),
                })
                .collect(),
        }
    }
}

impl TryFrom<KeyringJson> for Keyring {
    type Error = FormatError;

    fn try_from(json: KeyringJson) -> Result<Self, FormatError> {
        if json.epochs.is_empty() {
            return Err(FormatError::NoEpoch);
        }
        Ok(Self {
            id_key: encoding::decode_array(&json.id_key, "id_key")?,
            identity_private_key: encoding::decode_array(
                &json.identity_private_key,
                "identity_private_key",
            )?,
            identity_public_key: encoding::decode_array(
                &json.identity_public_key,
                "identity_public_key",
            )?,
            recovery_code: json.recovery_code,
            epochs: json
                .epochs
                .into_iter()
                .map(|epoch| {
                    Ok(Epoch {
                        number: epoch.epoch,
                        key: encoding::decode_array(&epoch.key, "epoch key")?,
                    })
                })
                .collect::<Result<_, FormatError>>()?,
        })
    }
}

/// How a wrap's key was arrived at.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WrapMethod {
    /// From the account's recovery code. Always present: it is the only
    /// wrap on an account whose owner has never set a passphrase.
    Recovery,
    /// From a passphrase the user chose. Optional, and added later if at all.
    Passphrase,
}

impl WrapMethod {
    fn wire_name(self) -> &'static str {
        match self {
            Self::Recovery => "recovery",
            Self::Passphrase => "passphrase",
        }
    }

    fn from_wire(name: &str) -> Result<Self, FormatError> {
        match name {
            "recovery" => Ok(Self::Recovery),
            "passphrase" => Ok(Self::Passphrase),
            other => Err(FormatError::UnknownWrapMethod(other.to_owned())),
        }
    }
}

/// One sealed copy of the keyring, and what it takes to open it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KeyringWrap {
    pub method: WrapMethod,
    pub sealed: Sealed,
    /// Present only for [`WrapMethod::Passphrase`]: a full-entropy code
    /// needs no stretching, so it carries neither cost nor salt.
    pub cost: Option<PassphraseCost>,
    pub salt: Option<Vec<u8>>,
}

/// Everything the server holds about an account's keys, and cannot read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KeyMaterial {
    pub wraps: Vec<KeyringWrap>,
}

impl KeyMaterial {
    pub fn has_passphrase(&self) -> bool {
        self.wrap_for(WrapMethod::Passphrase).is_some()
    }

    pub fn wrap_for(&self, method: WrapMethod) -> Option<&KeyringWrap> {
        self.wraps.iter().find(|wrap| wrap.method == method)
    }

    pub fn encode(&self) -> Result<String, FormatError> {
        Ok(serde_json::to_string(&KeyMaterialJson::from(self))?)
    }

    pub fn decode(json: &str) -> Result<Self, FormatError> {
        serde_json::from_str::<KeyMaterialJson>(json)?.try_into()
    }
}

#[derive(Serialize, Deserialize)]
struct KeyMaterialJson {
    v: u32,
    wraps: Vec<WrapJson>,
}

#[derive(Serialize, Deserialize)]
struct WrapJson {
    method: String,
    kdf: KdfJson,
    nonce: String,
    keyring: String,
}

/// `{"alg": "hkdf-sha256"}` for a recovery wrap; the Argon2id cost and the
/// salt beside `alg` for a passphrase wrap.
#[derive(Serialize, Deserialize)]
struct KdfJson {
    alg: String,
    #[serde(flatten, skip_serializing_if = "Option::is_none")]
    cost: Option<PassphraseCost>,
    #[serde(skip_serializing_if = "Option::is_none")]
    salt: Option<String>,
}

impl From<&KeyMaterial> for KeyMaterialJson {
    fn from(material: &KeyMaterial) -> Self {
        Self {
            v: 1,
            wraps: material.wraps.iter().map(WrapJson::from).collect(),
        }
    }
}

impl From<&KeyringWrap> for WrapJson {
    fn from(wrap: &KeyringWrap) -> Self {
        let kdf = match wrap.method {
            WrapMethod::Recovery => KdfJson {
                alg: "hkdf-sha256".to_owned(),
                cost: None,
                salt: None,
            },
            WrapMethod::Passphrase => KdfJson {
                alg: "argon2id".to_owned(),
                cost: wrap.cost,
                salt: Some(encoding::encode(
                    wrap.salt.as_deref().unwrap_or(&[]),
                )),
            },
        };
        Self {
            method: wrap.method.wire_name().to_owned(),
            kdf,
            nonce: encoding::encode(&wrap.sealed.nonce),
            keyring: encoding::encode(&wrap.sealed.ciphertext),
        }
    }
}

impl TryFrom<KeyMaterialJson> for KeyMaterial {
    type Error = FormatError;

    fn try_from(json: KeyMaterialJson) -> Result<Self, FormatError> {
        if json.wraps.is_empty() {
            return Err(FormatError::NoWrap);
        }
        Ok(Self {
            wraps: json
                .wraps
                .into_iter()
                .map(KeyringWrap::try_from)
                .collect::<Result<_, _>>()?,
        })
    }
}

impl TryFrom<WrapJson> for KeyringWrap {
    type Error = FormatError;

    fn try_from(json: WrapJson) -> Result<Self, FormatError> {
        let method = WrapMethod::from_wire(&json.method)?;
        let (cost, salt) = match method {
            WrapMethod::Recovery => (None, None),
            WrapMethod::Passphrase => passphrase_parameters(&json.kdf)?,
        };
        Ok(Self {
            method,
            sealed: Sealed {
                nonce: encoding::decode_array::<NONCE_LENGTH>(
                    &json.nonce,
                    "nonce",
                )?,
                ciphertext: encoding::decode(&json.keyring, "keyring")?,
            },
            cost,
            salt,
        })
    }
}

fn passphrase_parameters(
    kdf: &KdfJson,
) -> Result<(Option<PassphraseCost>, Option<Vec<u8>>), FormatError> {
    match (&kdf.cost, &kdf.salt) {
        (Some(cost), Some(salt)) => {
            Ok((Some(*cost), Some(encoding::decode(salt, "salt")?)))
        }
        _ => Err(FormatError::PassphraseWrapWithoutCost),
    }
}
