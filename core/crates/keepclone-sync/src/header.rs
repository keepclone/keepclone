//! What is sealed: a small header in front of the document's bytes.
//!
//! ```text
//! u16 BE header length ‖ header JSON ‖ document bytes
//! {"type": "settings", "format": 1, "min_read": 1, "min_write": 1}
//! ```
//!
//! Inside the envelope and its padding, so the server learns neither
//! what a record is nor which generation wrote it. `type` names what the
//! record *is*; whether a row is a checkpoint or a delta is `kind`, beside
//! the record id on the wire, because the server needs that to compact.
//! The three generations are ADR-0026's rungs.
//!
//! **How the engine treats a record differs only by its class** — a
//! note, which an account holds many of, or one of the singleton account
//! records — and every such question is a method on [`RecordType`] here,
//! each with its reason (ADR-0023's 2026-10-09 entry). The rest of the
//! crate asks the method and names no kind.

use keepclone_document::Settings;
use serde::{Deserialize, Serialize};

/// The payload generation this build writes, and the newest it reads.
pub const GENERATION: u32 = 1;

const LENGTH_PREFIX: usize = 2;

/// What a record is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum RecordType {
    Settings,
    Labels,
    Devices,
    Note,
}

impl RecordType {
    pub fn wire_name(self) -> &'static str {
        match self {
            Self::Settings => "settings",
            Self::Labels => "labels",
            Self::Devices => "devices",
            Self::Note => "note",
        }
    }

    /// `None` for a type this build does not know, which a reader holds
    /// for a build that does rather than guessing at.
    pub fn from_wire(name: &str) -> Option<Self> {
        match name {
            "settings" => Some(Self::Settings),
            "labels" => Some(Self::Labels),
            "devices" => Some(Self::Devices),
            "note" => Some(Self::Note),
            _ => None,
        }
    }

    /// Every type this build knows, in declaration order.
    pub const ALL: [Self; 4] =
        [Self::Settings, Self::Labels, Self::Devices, Self::Note];

    /// The one type an account holds many of: what a listing of the
    /// notes, or a walk of them, selects by its wire name.
    pub const MANY: Self = Self::Note;

    /// The types found through a pointer in the settings record, which
    /// a pass adopts and republishes into (ADR-0018).
    pub const NAMED_BY_SETTINGS: [Self; 2] = [Self::Labels, Self::Devices];

    /// Whether an account holds many records of this type rather than
    /// one.
    pub fn is_many(self) -> bool {
        match self {
            Self::Note => true,
            Self::Settings | Self::Labels | Self::Devices => false,
        }
    }

    /// Whether a log that no longer names a record of this type means
    /// the account deleted it. An account record is never deleted by an
    /// absence (ADR-0013's 2026-08-12 entry, ADR-0027 §3).
    pub fn absence_is_delete(self) -> bool {
        match self {
            Self::Note => true,
            Self::Settings | Self::Labels | Self::Devices => false,
        }
    }

    /// Whether a record of this type cuts its history to its state. An
    /// account record does; a note keeps its history back to the
    /// horizon instead (ADR-0040).
    pub fn cuts(self) -> bool {
        match self {
            Self::Note => false,
            Self::Settings | Self::Labels | Self::Devices => true,
        }
    }

    /// Whether a record of this type that this device cannot bring in
    /// line keeps what the device owed as a copy of its own (ADR-0027's
    /// keep-both): a note behind the horizon, or deleted for good
    /// elsewhere. An account record rebuilds on the cut instead, and its
    /// deletion is a merge into the adopted record.
    pub fn forks(self) -> bool {
        match self {
            Self::Note => true,
            Self::Settings | Self::Labels | Self::Devices => false,
        }
    }

    /// Whether a stored checkpoint of this type lets the device drop the
    /// history the horizon leaves out. An account record keeps all of
    /// its history, which its cut already bounds (ADR-0040).
    pub fn compacts_to_horizon(self) -> bool {
        match self {
            Self::Note => true,
            Self::Settings | Self::Labels | Self::Devices => false,
        }
    }

    /// Whether a record of this type names pictures, whose blobs its
    /// leaving owes a delete (ADR-0014).
    pub fn names_pictures(self) -> bool {
        match self {
            Self::Note => true,
            Self::Settings | Self::Labels | Self::Devices => false,
        }
    }

    /// The id of the record of this type the settings point at, `None`
    /// for a type no pointer names.
    pub fn adopted_id(self, settings: &Settings) -> Option<String> {
        match self {
            Self::Labels => settings.labels_record_id(),
            Self::Devices => settings.devices_record_id(),
            Self::Settings | Self::Note => None,
        }
    }
}

/// A header as read, before its type is judged.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Header {
    #[serde(rename = "type")]
    pub record_type: String,
    pub format: u32,
    pub min_read: u32,
    pub min_write: u32,
}

impl Header {
    /// The header this build writes on every row of `record_type`.
    pub fn current(record_type: RecordType) -> Self {
        Self {
            record_type: record_type.wire_name().to_owned(),
            format: GENERATION,
            min_read: GENERATION,
            min_write: GENERATION,
        }
    }
}

/// The body sealed for a row: the header, then the document's bytes.
pub fn frame(
    record_type: RecordType,
    document: &[u8],
) -> Result<Vec<u8>, MalformedBody> {
    let header = serde_json::to_vec(&Header::current(record_type))
        .map_err(|_| MalformedBody)?;
    let length = u16::try_from(header.len()).map_err(|_| MalformedBody)?;
    let mut body = Vec::with_capacity(LENGTH_PREFIX + header.len());
    body.extend_from_slice(&length.to_be_bytes());
    body.extend_from_slice(&header);
    body.extend_from_slice(document);
    Ok(body)
}

/// The header and the document's bytes of an opened body.
///
/// Fails closed: a missing field, a generation below 1, or three that are
/// out of order (`min_read <= min_write <= format`) is malformed, never a
/// default.
pub fn split(body: &[u8]) -> Result<(Header, &[u8]), MalformedBody> {
    let (prefix, rest) = body
        .split_first_chunk::<LENGTH_PREFIX>()
        .ok_or(MalformedBody)?;
    let length = usize::from(u16::from_be_bytes(*prefix));
    if length > rest.len() {
        return Err(MalformedBody);
    }
    let (header, document) = rest.split_at(length);
    let header: Header =
        serde_json::from_slice(header).map_err(|_| MalformedBody)?;
    let ordered = 1 <= header.min_read
        && header.min_read <= header.min_write
        && header.min_write <= header.format;
    if !ordered {
        return Err(MalformedBody);
    }
    Ok((header, document))
}

/// The opened body is not a header and a document.
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("the sealed body is not a header and a document")]
pub struct MalformedBody;
