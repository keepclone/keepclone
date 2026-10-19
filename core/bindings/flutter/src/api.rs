//! What the generator reads: the facade's surface, function for function,
//! with bytes as `Vec<u8>` (a `Uint8List` in Dart) and each facade error
//! as an enum the Dart side gets as an exception class. The names are the
//! facade's, so a vector that fails through this binding names the same
//! primitive it would name through the wasm one.
//!
//! Every function but two is asynchronous on the Dart side, the
//! generator's default: the settled-cost unlock holds a thread for a
//! good part of a second, and a shell must never hold its UI thread for
//! that. The two are [`removed_by_return`] and [`title_insertion`],
//! which a text field needs answered before the next frame, and which
//! are pure (`core/doc/architecture/bindings.md`).

use std::fmt::Display;
use std::sync::{Mutex, MutexGuard};

// `anyhow::Result<T, E>` defaults `E`, so the two-parameter spellings
// below are the std one; the one-parameter spelling is what tells the
// generator a Dart callback may fail.
use anyhow::Result;
use flutter_rust_bridge::{DartFnFuture, frb};
use keepclone_core::SecretString;
use keepclone_core::application::messages::{
    Command, CoreEvent, Reply, ThemeColours, UploadMover,
};

use crate::actor::{self, EventSink};
use crate::frb_generated::StreamSink;
use crate::secrets::DartStore;

/// The core's own version, for a shell to show and a log to name.
pub fn version() -> String {
    keepclone_core::version().to_owned()
}

/// The app's colours: the two schemes the shell builds its theme from,
/// and the palette the colour sheet offers ([`keepclone_core::theme`]).
/// Pure, so it needs the library loaded and no started core, and it
/// cannot fail; a shell reads it once, before its first frame.
pub fn theme() -> ThemeColours {
    keepclone_core::theme()
}

/// How many characters, in Unicode scalar values, a return on `line`
/// removes while the note's checkboxes are hidden: the whole line where
/// a return there ends a list, 0 on any other line
/// ([`keepclone_core::removed_by_return`]).
///
/// **Synchronous on the Dart side**, as [`title_insertion`] is: a text
/// field asks it inside the keyboard's report and draws the answer in
/// the same frame, which no `Future` can. It may be because it is
/// pure — no actor, no session, no storage, no lock, answered from
/// `line` alone — so it holds the calling thread no longer than a Dart
/// function over the same string would. It needs the library loaded and
/// no started core.
#[frb(sync)]
pub fn removed_by_return(line: String) -> u32 {
    keepclone_core::removed_by_return(&line)
}

/// What a title insert of `text` writes into a title of `title_length`
/// scalars, counted without the range the same edit deletes
/// ([`keepclone_core::title_insertion`]): the text with its line breaks
/// folded into spaces and cut to the room below 999 characters, and
/// whether it was cut.
///
/// **Synchronous on the Dart side**, and pure, for the reasons
/// [`removed_by_return`] gives: the title field asks it before it draws
/// a keystroke or a paste.
#[frb(sync)]
pub fn title_insertion(title_length: u32, text: String) -> TitleInsertion {
    let insertion = keepclone_core::title_insertion(title_length, &text);
    TitleInsertion {
        text: insertion.text,
        cut: insertion.cut,
    }
}

/// What [`title_insertion`] answers: the text the insert writes, and
/// whether anything of what was asked was left out to stay at the limit.
/// A fold alone is not a cut.
pub struct TitleInsertion {
    pub text: String,
    pub cut: bool,
}

/// Subscribes the shell's event stream, installs its secret store and
/// opens the database, starting the core if this is the first call, or
/// if the core's thread has died.
///
/// A second call over a live thread re-subscribes rather than refusing,
/// because a Dart-only hot restart makes one every time: the isolate
/// that held the previous sink and the previous three closures is gone,
/// and the session, its thread and the database are not. Such a call
/// reads neither `database_path` nor `mover` — one process holds one
/// session. A call over a thread that died starts a fresh one over this
/// call's path, mover, sink and store, as the first call does
/// (`core/doc/architecture/bindings.md`).
///
/// `mover` says who sends a picture's upload for every account the
/// session opens: the core itself, or the shell, from the orders the
/// core hands out ([`UploadMover`]).
///
/// **It returns once the new sink is installed, or once the slot holds
/// the actor**, and `stream_dart_await` makes the Dart side a
/// `Future<Stream<CoreEvent>>` that answers then: an `Err` is thrown
/// from that future as `CoreUnavailable`. A shell that sends its first
/// command after the future has answered is the only thing that orders
/// this pool job against `dispatch` on frb's runtime
/// (`core/doc/architecture/bindings.md`).
///
/// Every callback is fallible, because the infallible form turns a Dart
/// throw into a Rust panic (`core/doc/architecture/bindings.md`). The
/// shell's adapter answers rather than throws all the same, and times
/// its own platform call out: nothing on this side cancels a callback
/// that never answers.
#[frb(stream_dart_await)]
pub fn start(
    sink: StreamSink<CoreEvent>,
    database_path: String,
    mover: UploadMover,
    read: impl Fn(String) -> DartFnFuture<Result<StoreEntry>>
    + Send
    + Sync
    + 'static,
    write: impl Fn(String, String) -> DartFnFuture<Result<StoreWrite>>
    + Send
    + Sync
    + 'static,
    remove: impl Fn(String) -> DartFnFuture<Result<StoreWrite>>
    + Send
    + Sync
    + 'static,
) -> Result<(), CoreUnavailable> {
    let store =
        DartStore::new(Box::new(read), Box::new(write), Box::new(remove));
    actor::start(database_path, mover, Box::new(sink), Box::new(store))
}

/// Replaces a database the core could not open with a new one bound to
/// the same account, from the secret store's entries
/// ([`keepclone_core::start_over`]): what a shell offers after a
/// [`start`] refused `CannotOpen`, `Stopped` or `NotStarted`. It sends
/// no command; the next [`start`] opens the new database and settles
/// where the kept keys say.
///
/// **Refused `CoreRunning`, with nothing removed, while a live core
/// holds the database**, and no [`start`] runs while this does: both
/// take the process's one slot, and this holds it to the end. A core
/// whose thread died does not count as live; the next [`start`]
/// replaces it.
///
/// A plain function, so frb runs it as a job on its thread pool and
/// Dart gets a `Future<void>`. The work runs on a short-lived thread of
/// its own, over a runtime of its own, because the secret store's reads
/// are Dart callbacks that answer into it; the job waits for that
/// thread's answer (`core/doc/architecture/bindings.md`). The callbacks
/// are [`start`]'s three, with the same contract.
pub fn start_over(
    database_path: String,
    read: impl Fn(String) -> DartFnFuture<Result<StoreEntry>>
    + Send
    + Sync
    + 'static,
    write: impl Fn(String, String) -> DartFnFuture<Result<StoreWrite>>
    + Send
    + Sync
    + 'static,
    remove: impl Fn(String) -> DartFnFuture<Result<StoreWrite>>
    + Send
    + Sync
    + 'static,
) -> Result<(), CoreStartOverError> {
    let store =
        DartStore::new(Box::new(read), Box::new(write), Box::new(remove));
    actor::start_over(database_path, Box::new(store))
}

/// One command, answered — with every event it raised already on the
/// stream, in the order the core returned them.
///
/// The shell mints `command_id`, so an event carrying
/// `Origin::Local { command_id }` is recognisable as this call's own
/// echo before this call has answered.
///
/// `async`, so frb runs it on its async runtime rather than on a worker
/// of its thread pool: a command the core parks on its call — a device
/// list, a revocation, a picture's bytes — waits as a future and holds
/// no thread, however many are parked
/// (`core/doc/architecture/bindings.md`).
pub async fn dispatch(
    command_id: u32,
    command: Command,
) -> Result<Reply, CoreUnavailable> {
    actor::dispatch(command_id, command).await
}

impl EventSink for StreamSink<CoreEvent> {
    fn push(&self, event: CoreEvent) {
        let _ = self.add(event);
    }
}

/// What the shell's secret store answered a read.
///
/// **The refusal rides the success side, and the `Err` is the shell's
/// adapter having thrown after all.** `flutter_rust_bridge` 2.13 writes
/// a Dart callback's catch arm as its own `AnyhowException` whatever the
/// declared error type is, so the only fallible callback form whose Dart
/// half compiles is `Result<T>` over `anyhow` — and a typed refusal
/// therefore has to be a value (`core/doc/architecture/bindings.md`).
pub enum StoreEntry {
    /// The entry, or `None` where it was never written. Removing one
    /// that is not there is not an error either.
    Value {
        value: Option<String>,
    },
    Failed {
        failure: ShellStoreError,
    },
}

/// What the shell's secret store answered a write or a remove.
pub enum StoreWrite {
    Done,
    Failed { failure: ShellStoreError },
}

/// Why the shell's secret store would not do it.
///
/// The shell says which of the port's two failures it met, because only
/// the shell knows: `unavailable` is a keychain that is not there — a
/// device not unlocked since it booted — and anything else is a store
/// that answered and refused. The two reach a screen as different
/// refusals, which is why this is not one flag fewer. A shell must not
/// put the value it was asked to store into `message`.
pub struct ShellStoreError {
    pub unavailable: bool,
    pub message: String,
}

/// There is no core to answer with.
///
/// It is not a refusal the account can have: every one of those is a
/// [`keepclone_core::application::messages::Failure`] on
/// `Reply::Refused`. This is the binding's own, and it says the actor is
/// not there — which a shell answers by calling [`start`] again, or,
/// where the database would not open, by offering [`start_over`].
#[derive(Debug)]
pub struct CoreUnavailable {
    pub kind: CoreUnavailableKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreUnavailableKind {
    /// No [`start`] has been made in this process.
    NotStarted,
    /// The database or the runtime the core needs would not open.
    CannotOpen,
    /// The thread that owned the session is gone.
    Stopped,
    /// The storage would not carry the write-ahead log; `message` names
    /// the journal mode SQLite kept. Clearing the database would not
    /// help, because the same storage answers the same.
    JournalModeRefused,
    /// A newer build of the core wrote the database, and this one will
    /// not read it; `message` names both schema versions. Installing
    /// that build again opens it.
    SchemaAhead,
    /// The device has no room left for the database; `message` is the
    /// core's. Freeing space on the device is the cure.
    DeviceFull,
}

impl CoreUnavailable {
    pub(crate) fn not_started() -> Self {
        Self {
            kind: CoreUnavailableKind::NotStarted,
            message: "the core has not been started".to_owned(),
        }
    }

    pub(crate) fn cannot_open(reason: impl Display) -> Self {
        Self {
            kind: CoreUnavailableKind::CannotOpen,
            message: reason.to_string(),
        }
    }

    pub(crate) fn stopped() -> Self {
        Self {
            kind: CoreUnavailableKind::Stopped,
            message: "the core stopped".to_owned(),
        }
    }

    /// The database's own refusal to open or to migrate: a kind of its
    /// own for each cause a shell says apart, `CannotOpen` for the rest.
    /// `message` keeps the core's text whatever the kind.
    pub(crate) fn storage_refused(
        refusal: keepclone_core::StorageError,
    ) -> Self {
        use keepclone_core::StorageError as Refusal;
        let kind = match refusal {
            Refusal::JournalModeRefused { .. } => {
                CoreUnavailableKind::JournalModeRefused
            }
            Refusal::SchemaAhead { .. } => CoreUnavailableKind::SchemaAhead,
            Refusal::DeviceFull => CoreUnavailableKind::DeviceFull,
            _ => return Self::cannot_open(refusal),
        };
        Self {
            kind,
            message: refusal.to_string(),
        }
    }

    /// The session's refusal to open over a database that did: a
    /// storage error by [`Self::storage_refused`], since the migrate is
    /// where a newer file or a full device is met, and `CannotOpen` for
    /// the rest.
    pub(crate) fn session_refused(
        refusal: keepclone_core::EnrolmentError,
    ) -> Self {
        match refusal {
            keepclone_core::EnrolmentError::Storage(storage) => {
                Self::storage_refused(storage)
            }
            other => Self::cannot_open(other),
        }
    }
}

/// Why [`start_over`] stopped. A struct with a plain enum, in
/// [`CoreUnlockError`]'s shape; `message` is for the log, never for a
/// screen, and names no entry's value.
#[derive(Debug)]
pub struct CoreStartOverError {
    pub kind: CoreStartOverErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreStartOverErrorKind {
    /// A live core holds the database; nothing was removed.
    CoreRunning,
    /// The secret store would not answer its reads; nothing was removed.
    Keystore,
    /// A file would not go, the new database would not be written, or
    /// the thread doing it was lost. Calling again finishes it.
    Database,
}

impl CoreStartOverError {
    pub(crate) fn core_running() -> Self {
        Self {
            kind: CoreStartOverErrorKind::CoreRunning,
            message: "a running core holds the database".to_owned(),
        }
    }

    pub(crate) fn database(reason: impl Display) -> Self {
        Self {
            kind: CoreStartOverErrorKind::Database,
            message: reason.to_string(),
        }
    }
}

impl From<keepclone_core::StartOverError> for CoreStartOverError {
    fn from(error: keepclone_core::StartOverError) -> Self {
        use keepclone_core::StartOverError as Inner;
        match error {
            Inner::SecureStore(_) => Self {
                kind: CoreStartOverErrorKind::Keystore,
                message: error.to_string(),
            },
            Inner::Storage(_) => Self::database(error),
        }
    }
}

/// A secret on its way into a command. The plaintext never becomes a
/// Dart string: what crosses back is a handle with nothing to print.
pub fn secret_from_text(text: String) -> SecretString {
    SecretString::from(text)
}

/// The one way back to the plaintext, and the line a reviewer greps for.
pub fn reveal_secret(secret: &SecretString) -> String {
    secret.reveal().to_owned()
}

/// The keyring document for the account, or [`CoreUnlockError::WrongSecret`],
/// which says no more than that.
pub fn unlock(
    material_json: String,
    secret: String,
) -> Result<String, CoreUnlockError> {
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
) -> Result<Vec<u8>, CoreStretchError> {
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
) -> Result<Vec<u8>, CoreCryptoError> {
    Ok(keepclone_core::derive_from_high_entropy(&secret, &info)?)
}

/// An absent `salt` is the RFC's HashLen zero bytes.
pub fn hkdf_sha256(
    input_key_material: Vec<u8>,
    salt: Option<Vec<u8>>,
    info: Vec<u8>,
    length: u32,
) -> Result<Vec<u8>, CoreCryptoError> {
    Ok(keepclone_core::hkdf_sha256(
        &input_key_material,
        salt.as_deref(),
        &info,
        length as usize,
    )?)
}

/// A nonce and the ciphertext it belongs to, tag appended.
pub struct CoreSealed {
    pub nonce: Vec<u8>,
    pub ciphertext: Vec<u8>,
}

impl From<keepclone_core::Sealed> for CoreSealed {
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
) -> Result<CoreSealed, CoreCryptoError> {
    Ok(keepclone_core::seal(&key, &plaintext, &aad)?.into())
}

/// For a vector, which records the nonce the reference drew; a shell
/// seals with [`seal`].
pub fn seal_with_nonce(
    key: Vec<u8>,
    nonce: Vec<u8>,
    plaintext: Vec<u8>,
    aad: Vec<u8>,
) -> Result<CoreSealed, CoreCryptoError> {
    Ok(keepclone_core::seal_with_nonce(&key, &nonce, &plaintext, &aad)?.into())
}

pub fn open(
    key: Vec<u8>,
    nonce: Vec<u8>,
    ciphertext: Vec<u8>,
    aad: Vec<u8>,
) -> Result<Vec<u8>, CoreCryptoError> {
    Ok(keepclone_core::open(&key, &nonce, &ciphertext, &aad)?)
}

pub struct CoreIdentityKeyPair {
    pub private_key: Vec<u8>,
    pub public_key: Vec<u8>,
}

pub fn new_identity_key_pair() -> Result<CoreIdentityKeyPair, CoreCryptoError> {
    let pair = keepclone_core::new_identity_key_pair()?;
    Ok(CoreIdentityKeyPair {
        private_key: pair.private_key,
        public_key: pair.public_key,
    })
}

pub fn public_key_of(private_key: Vec<u8>) -> Result<Vec<u8>, CoreCryptoError> {
    Ok(keepclone_core::public_key_of(&private_key)?)
}

pub fn settings_id(id_key: Vec<u8>) -> Result<String, CoreCryptoError> {
    Ok(keepclone_core::settings_id(&id_key)?)
}

/// One open database; `location` is a file path on this side of the
/// bridge. Opaque to Dart: a handle with methods, never a value.
///
/// The generator shares an opaque value between threads behind a lock
/// that needs `Sync`, and a SQLite connection is `Send` but not `Sync`
/// (`rusqlite`), so the handle serialises its own calls with a `Mutex`
/// and every method takes `&self`. `close` empties it; a call after that
/// is [`CoreStorageErrorKind::Closed`].
#[frb(opaque)]
pub struct CoreStorage(Mutex<Option<keepclone_core::Storage>>);

impl CoreStorage {
    pub fn open(location: String) -> Result<CoreStorage, CoreStorageError> {
        let inner = keepclone_core::Storage::open(&location)?;
        Ok(CoreStorage(Mutex::new(Some(inner))))
    }

    /// The SQLite VFS this build opens on.
    pub fn vfs_name() -> String {
        keepclone_core::Storage::vfs_name().to_owned()
    }

    /// Brings the schema to the version this build knows; returns it.
    pub fn migrate(&self) -> Result<u32, CoreStorageError> {
        self.with_open(|storage| storage.migrate())
    }

    pub fn schema_version(&self) -> Result<u32, CoreStorageError> {
        self.with_open(|storage| storage.schema_version())
    }

    /// `null` when the key was never set.
    pub fn meta_get(
        &self,
        key: String,
    ) -> Result<Option<String>, CoreStorageError> {
        self.with_open(|storage| storage.meta_get(&key))
    }

    pub fn meta_set(
        &self,
        key: String,
        value: String,
    ) -> Result<(), CoreStorageError> {
        self.with_open(|storage| storage.meta_set(&key, &value))
    }

    /// Closes the file; the handle is unusable afterwards.
    pub fn close(&self) -> Result<(), CoreStorageError> {
        let inner = self.lock()?.take().ok_or_else(CoreStorageError::closed)?;
        Ok(inner.close()?)
    }

    fn with_open<T>(
        &self,
        call: impl FnOnce(
            &mut keepclone_core::Storage,
        ) -> Result<T, keepclone_core::StorageError>,
    ) -> Result<T, CoreStorageError> {
        let mut guard = self.lock()?;
        let storage = guard.as_mut().ok_or_else(CoreStorageError::closed)?;
        Ok(call(storage)?)
    }

    fn lock(
        &self,
    ) -> Result<MutexGuard<'_, Option<keepclone_core::Storage>>, CoreStorageError>
    {
        self.0.lock().map_err(|_| CoreStorageError {
            kind: CoreStorageErrorKind::Database,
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
pub struct CoreUnlockError {
    pub kind: CoreUnlockErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreUnlockErrorKind {
    WrongSecret,
    /// The key material is not the document the specification describes.
    Format,
    /// The passphrase wrap carries a cost argon2id refuses.
    Cost,
}

impl From<keepclone_core::UnlockError> for CoreUnlockError {
    fn from(error: keepclone_core::UnlockError) -> Self {
        use keepclone_core::UnlockError as Inner;
        let kind = match error {
            Inner::WrongSecret => CoreUnlockErrorKind::WrongSecret,
            Inner::Format(_) => CoreUnlockErrorKind::Format,
            Inner::Cost(_) => CoreUnlockErrorKind::Cost,
        };
        Self {
            kind,
            message: error.to_string(),
        }
    }
}

/// Argon2id refused the cost or the salt.
#[derive(Debug)]
pub struct CoreStretchError {
    pub message: String,
}

impl From<keepclone_core::StretchError> for CoreStretchError {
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
pub struct CoreCryptoError {
    pub kind: CoreCryptoErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreCryptoErrorKind {
    WrongLength,
    Kdf,
    Random,
    PlaintextTooLong,
    DecryptionFailure,
}

impl From<keepclone_core::CryptoError> for CoreCryptoError {
    fn from(error: keepclone_core::CryptoError) -> Self {
        use keepclone_core::CryptoError as Inner;
        let kind = match error {
            Inner::WrongLength { .. } => CoreCryptoErrorKind::WrongLength,
            Inner::Kdf(_) => CoreCryptoErrorKind::Kdf,
            Inner::Random => CoreCryptoErrorKind::Random,
            Inner::PlaintextTooLong => CoreCryptoErrorKind::PlaintextTooLong,
            Inner::DecryptionFailure => CoreCryptoErrorKind::DecryptionFailure,
        };
        Self {
            kind,
            message: error.to_string(),
        }
    }
}

/// Why the database refused. The browser-only variants of the facade's
/// enum cannot occur on this side of the bridge and fold into `Database`,
/// as a full device does: the shell offers nothing different for it on
/// opening, and the message says it. The sync status is where a full
/// device is named.
#[derive(Debug)]
pub struct CoreStorageError {
    pub kind: CoreStorageErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreStorageErrorKind {
    Database,
    /// The file was written by a newer core than this one.
    SchemaAhead,
    /// A call on a handle after its `close`.
    Closed,
    /// The storage would not carry the write-ahead log; `message` names
    /// the journal mode SQLite kept.
    JournalModeRefused,
}

impl CoreStorageError {
    fn closed() -> Self {
        Self {
            kind: CoreStorageErrorKind::Closed,
            message: "the database handle was closed".to_owned(),
        }
    }
}

impl From<keepclone_core::StorageError> for CoreStorageError {
    fn from(error: keepclone_core::StorageError) -> Self {
        use keepclone_core::StorageError as Inner;
        let kind = match error {
            Inner::SchemaAhead { .. } => CoreStorageErrorKind::SchemaAhead,
            Inner::JournalModeRefused { .. } => {
                CoreStorageErrorKind::JournalModeRefused
            }
            Inner::Database(_)
            | Inner::DeviceFull
            | Inner::VfsNotInstalled
            | Inner::Vfs(_) => CoreStorageErrorKind::Database,
        };
        Self {
            kind,
            message: error.to_string(),
        }
    }
}
