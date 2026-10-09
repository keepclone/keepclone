//! A string the core carries but nothing may print.
//!
//! Three things travel through the lifecycle that a log line, a panic or
//! a `Debug` on the struct around them must never carry out of the
//! process: the device token, an API key, and the recovery code — which
//! is key material and the only opener of a keyring nobody has a
//! passphrase for (`doc/recovery.md`).

use std::fmt;

use zeroize::{Zeroize, ZeroizeOnDrop};

/// A secret, as the string it is on the wire and on a screen.
///
/// Its `Debug` prints a placeholder, so a struct holding one may derive
/// `Debug` and still be safe to print, and its bytes are wiped when it
/// drops. [`SecretString::reveal`] is the one way back to the string,
/// which is what makes every place that needs the secret itself a line a
/// reviewer can find.
///
/// Its `PartialEq` is the derived one and not constant-time. It is there
/// because `Command` carries secrets and derives `PartialEq`, for tests
/// that compare commands; nothing checks a secret by comparing it, and a
/// check that did would need a constant-time comparison instead.
#[derive(Clone, Default, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct SecretString(String);

impl SecretString {
    /// The secret itself, for the one caller that has to send or show it.
    pub fn reveal(&self) -> &str {
        &self.0
    }
}

impl From<String> for SecretString {
    fn from(secret: String) -> Self {
        Self(secret)
    }
}

impl From<&str> for SecretString {
    fn from(secret: &str) -> Self {
        Self(secret.to_owned())
    }
}

impl fmt::Debug for SecretString {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("SecretString(redacted)")
    }
}

/// The one place a secret deliberately becomes bytes on the way out.
///
/// Written by hand rather than derived, so it is a line a reviewer can
/// find: it exists because the vocabulary a shell speaks has to carry a
/// passphrase in and a recovery code back, and the wire between the core
/// and its shell is the only thing entitled to see one. `Debug` still
/// redacts, which is what keeps every log line and every panic safe.
impl serde::Serialize for SecretString {
    fn serialize<S: serde::Serializer>(
        &self,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.0)
    }
}

impl<'de> serde::Deserialize<'de> for SecretString {
    fn deserialize<D: serde::Deserializer<'de>>(
        deserializer: D,
    ) -> Result<Self, D::Error> {
        Ok(Self(String::deserialize(deserializer)?))
    }
}
