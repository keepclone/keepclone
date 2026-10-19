//! The facade both shells consume, through `flutter_rust_bridge` on a phone
//! and `wasm-bindgen` in a browser worker. A shell sees this crate and
//! nothing behind it, so the surface is what the shells need and no more:
//! the unlock, the storage it will keep the account in, and the `aead-1`
//! primitives one by one — those so the conformance vectors can be driven
//! through each binding, and a failing vector names the primitive that
//! moved rather than "the unlock" — and, natively, the `Account`: notes
//! edited through a session, labels, device names, the settings record,
//! and the passes that sync them. The browser's side of the account comes
//! with the task that has a caller for it. In front of all of it, the
//! account's lifecycle: what a device knows about itself, the
//! `SecureStore` a shell fills with the platform's secret store, and the
//! `Enrolment` that gets from a server address to an open account.
//!
//! Everything crosses as strings and byte slices; errors are enums a
//! binding can match on, with a message for the person behind the shell.

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod account;
mod api;
/// The state a screen draws and the commands it accepts (ADR-0038): one
/// command vocabulary in, one reply and one event out, and views a shell
/// opens, sizes and windows. `application::messages` is the whole of
/// what crosses, and it is free of the `cfg` that keeps the account
/// native.
pub mod application;
mod colour;
mod crypto;
mod device;
mod enrolment;
mod image;
mod ports;
mod secret;
mod server_address;
mod storage;

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use account::{
    Account, AccountError, AccountStatus, ApiKeyListing, AttachmentStanding,
    AttachmentsNotOnDevice, DeletedForever, DeviceListing, ForkNotice,
    KeptCopy, KeptNote, LabelPurge, MintedApiKey, NoteChanges, NoteListing,
    NoteMove, NoteOperation, PassMoved, RecoveryKit, ServerConfig,
    SettingValue, SystemClock, TransferMoved, TransferOutcome,
    UndeliveredAttachments,
};

/// What [`Account`] itself speaks in, for a caller holding one directly
/// rather than going through a [`Session`].
///
/// Seven names live twice in this crate: `application::messages` restates
/// each of them for the shells, because the vocabulary that crosses a
/// bridge may carry nothing the account's own types carry (a `usize`, a
/// document type, a `cfg`). **A bare name has to name one type across
/// what a binding generator scans** — this crate's root and
/// `application::messages` — because the generator keys its types on the
/// bare name and not on the path: `flutter_rust_bridge` 2.13 picks an
/// arbitrary one of two and says so only at `INFO`
/// (`core/doc/architecture/bindings.md`), and `tsify` on the web side
/// emits by bare name too. So the shells reach the seven through
/// `application`, and the account's own are reached through here, off
/// the root. `tests/root_names.rs` fails while a root name is a different
/// item from the vocabulary type of the same name, and on any glob here.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub mod account_api {
    pub use crate::account::{
        AccountState, HeldRow, HoldReason, PassOutcome, QuarantinedRow,
        RecordKind, RowKind,
    };
}
/// The document's note as an [`Account`] hands it back and a
/// [`NoteOperation`] carries it: the stored `Note` and its `Line`s, and
/// the `Heading` and `Mark` an operation sets, as the document crate
/// defines them.
///
/// Each of the four names a different type in `application::messages`,
/// which restates the note as the editor's view a shell renders. The
/// rule [`account_api`] states keeps them off the root: the shells'
/// four keep their names, and the document's are reached through here.
///
/// The note's typed fields come through here too: the write of one
/// ([`FieldWrite`](keepclone_document::FieldWrite)), the rank, the copy's
/// origin and why it was made.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub mod document_api {
    pub use keepclone_document::{
        CopyCause, CopyOrigin, FieldWrite, Heading, Line, Mark, Note, Rank,
    };
}
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use application::{Application, NoAccountCause, Phase, Session};
/// What an [`Account`] caller passes and gets back beside a note, as the
/// document crate defines them: the label entry, an attachment, a
/// checklist, an edit and its anchor; and the clock a shell may hand the
/// account.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use keepclone_document::{
    Anchor, AttachmentRef, Checklist, ChecklistItem, Edit, LabelEntry,
};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use keepclone_sync::Clock;

pub use enrolment::{
    CreatedAccount, Enrolled, Enrolment, EnrolmentError, ServerInfo,
};
/// The lifecycle: what a device knows about itself, the port a shell
/// fills with its secret store, and the way onto an account.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use enrolment::{OpenedAccount, StartOverError, start_over};

/// What a device may be asked about itself. Only the readers: which
/// account these tables hold and where they sync is the lifecycle's to
/// set, so a shell cannot point the database at another account while
/// the secret store goes on holding the keyring of this one.
pub use device::{
    ACCOUNT_SETTINGS_ID_KEY, DEVICE_ID_KEY, DeviceError, SERVER_BASE_URL_KEY,
    account_settings_id, device_id, server_base_url,
};
pub use ports::{
    DEVICE_TOKEN_ENTRY, KEYRING_ENTRY, SERVER_BASE_URL_ENTRY, SecureStore,
    SecureStoreError,
};

/// The app's colours, the same on every platform (ADR-0033, P001): the
/// two schemes a shell builds its theme from and the palette a note's
/// colour is picked from, and what a note's stored colour paints. Both
/// are pure. A shell reads `theme` before its first frame, with no
/// started core; it never needs `note_colour`, whose answer every card
/// and note already carries.
pub use colour::{note_colour, theme};
/// The rules a picture is held to, which stay in Rust wherever the
/// shell's decoder measured it: the two caps, and what the leading bytes
/// say a picture is.
pub use image::{ENVELOPE_OVERHEAD_BYTES, MAX_PIXELS, sniff_media_type};
pub use secret::SecretString;
/// How the core reads a typed server address; the same reading decides
/// whether a credential may go there without the person's confirmation
/// (ADR-0044). A name typed with no scheme completes to `https://`, and
/// that completion is the screen's to show; the gate does not make it.
pub use server_address::{completion_of, verdict_on};

pub use crypto::{
    CryptoError, IdentityKeyPair, Sealed, StretchError, UnlockError,
    derive_from_high_entropy, hkdf_sha256, new_identity_key_pair, open,
    public_key_of, seal, seal_with_nonce, settings_id, stretch_passphrase,
    unlock,
};
#[cfg(all(target_family = "wasm", target_os = "unknown"))]
pub use storage::install_web_storage;
pub use storage::{Storage, StorageError};

/// The core's own version, for a shell to show and a log to name.
pub fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

/// How many characters, in Unicode scalar values, a return on `line`
/// removes while the note's checkboxes are hidden: the whole line where
/// it holds nothing but leading spaces and a list marker, since that
/// return ends the list and inserts no line; 0 on any other line.
///
/// The rule `SplitLine` applies, asked without a note. It reads no
/// account, no session and no storage, and answers from `line` alone, so
/// a shell may ask it on its UI thread and draw the answer in the frame
/// the return would otherwise be drawn in
/// (`core/doc/architecture/bindings.md`). Native until the browser's
/// shell, which needs it in the page as well as the worker (F099).
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub fn removed_by_return(line: &str) -> u32 {
    let removed = keepclone_document::marker::removed_by_return(line);
    u32::try_from(removed).unwrap_or(u32::MAX)
}

/// What a `TitleInsert` of `text` writes into a title of `title_length`
/// scalars, counted without the range the same edit deletes: `text`
/// with its line breaks folded into spaces and cut to the room left
/// below Keep's 999 characters, and whether it was cut.
///
/// The rule `TitleInsert` applies, asked without a note, so a shell may
/// ask it on its UI thread and draw the answer before the frame, as for
/// [`removed_by_return`]. The type stays off this crate's root: the
/// binding restates it under the same name, and a generator keys its
/// types on the bare name (`core/doc/architecture/bindings.md`).
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub fn title_insertion(
    title_length: u32,
    text: &str,
) -> keepclone_document::editor::TitleInsertion {
    let length = usize::try_from(title_length).unwrap_or(usize::MAX);
    keepclone_document::editor::title_insertion(length, text)
}
