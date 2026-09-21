//! The one port the shell fills: the platform's secret store.
//!
//! The core calls out through it in the middle of a command — a `Start`
//! reads both entries, and the enrolment ladder writes, puts back and
//! removes them in the order `F103`'s guarantees rest on — so the calls
//! reach Dart from the actor thread while a command is in flight, and
//! the order stays the core's.
//!
//! What a call can answer comes in two layers, and both are needed. A
//! keychain that refuses is a value — `StoreEntry::Failed` — because
//! that is a state a person can act on and the port has a variant for
//! each. A Dart adapter that threw despite promising not to is the
//! `Err`, which is what keeps `flutter_rust_bridge` from turning the
//! throw into a Rust panic (`core/doc/architecture/bindings.md`).

use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, Mutex, MutexGuard};

use anyhow::Result;
use flutter_rust_bridge::DartFnFuture;
use keepclone_core::{SecureStore, SecureStoreError};

use crate::api::{ShellStoreError, StoreEntry, StoreWrite};

/// One call on the shell's store, still to answer.
pub(crate) type StoreCall<T> = Pin<Box<dyn Future<Output = Result<T>> + Send>>;

/// The three entries the shell owns, behind a trait rather than behind
/// the Dart closures themselves — which is what lets the actor's own
/// tests stand in for a keychain with no Dart in the process.
pub(crate) trait ShellStore: Send {
    fn read(&self, name: String) -> StoreCall<StoreEntry>;

    fn write(&self, name: String, value: String) -> StoreCall<StoreWrite>;

    fn remove(&self, name: String) -> StoreCall<StoreWrite>;
}

/// The core's port, over whichever store the last `start` installed.
///
/// A session takes its store once and keeps it for the process's life,
/// and a hot restart leaves the previous isolate's closures dead. So
/// what a second `start` swaps is what is behind this handle, rather
/// than the session in front of it.
#[derive(Clone)]
pub(crate) struct ShellSecrets {
    store: Arc<Mutex<Box<dyn ShellStore>>>,
}

impl ShellSecrets {
    pub(crate) fn new(store: Box<dyn ShellStore>) -> Self {
        Self {
            store: Arc::new(Mutex::new(store)),
        }
    }

    /// Puts the live isolate's closures in place of the dead ones.
    pub(crate) fn install(&self, store: Box<dyn ShellStore>) {
        *self.held() = store;
    }

    /// A panic in a store call poisons nothing worth keeping: what the
    /// lock guards is a handle, not an invariant, so the handle is taken
    /// back rather than the port answering `Stopped` for ever after.
    fn held(&self) -> MutexGuard<'_, Box<dyn ShellStore>> {
        self.store
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

impl SecureStore for ShellSecrets {
    fn read(
        &self,
        name: &str,
    ) -> impl Future<Output = Result<Option<String>, SecureStoreError>> {
        let call = self.held().read(name.to_owned());
        async move {
            match call.await.map_err(threw)? {
                StoreEntry::Value { value } => Ok(value),
                StoreEntry::Failed { failure } => Err(refusal(failure)),
            }
        }
    }

    fn write(
        &self,
        name: &str,
        value: &str,
    ) -> impl Future<Output = Result<(), SecureStoreError>> {
        let call = self.held().write(name.to_owned(), value.to_owned());
        async move { written(call.await) }
    }

    fn remove(
        &self,
        name: &str,
    ) -> impl Future<Output = Result<(), SecureStoreError>> {
        let call = self.held().remove(name.to_owned());
        async move { written(call.await) }
    }
}

fn written(answered: Result<StoreWrite>) -> Result<(), SecureStoreError> {
    match answered.map_err(threw)? {
        StoreWrite::Done => Ok(()),
        StoreWrite::Failed { failure } => Err(refusal(failure)),
    }
}

/// The shell says which of the port's two failures it met, because only
/// the shell knows: a keychain that is not there yet is `Unavailable`
/// and one that answered and would not do it is `Refused`, and the two
/// reach a screen as different refusals.
fn refusal(error: ShellStoreError) -> SecureStoreError {
    match error.unavailable {
        true => SecureStoreError::Unavailable(error.message),
        false => SecureStoreError::Refused(error.message),
    }
}

/// The adapter threw where it promised to answer, so there is nothing to
/// classify. `Unavailable` rather than `Refused`, because no store
/// refused anything: what failed is the way to one.
fn threw(error: anyhow::Error) -> SecureStoreError {
    SecureStoreError::Unavailable(error.to_string())
}

type ReadEntry =
    Box<dyn Fn(String) -> DartFnFuture<Result<StoreEntry>> + Send + Sync>;
type WriteEntry = Box<
    dyn Fn(String, String) -> DartFnFuture<Result<StoreWrite>> + Send + Sync,
>;
type RemoveEntry =
    Box<dyn Fn(String) -> DartFnFuture<Result<StoreWrite>> + Send + Sync>;

/// The store as Dart fills it: three closures the generator handed over,
/// called from the actor thread.
pub(crate) struct DartStore {
    read: ReadEntry,
    write: WriteEntry,
    remove: RemoveEntry,
}

impl DartStore {
    pub(crate) fn new(
        read: ReadEntry,
        write: WriteEntry,
        remove: RemoveEntry,
    ) -> Self {
        Self {
            read,
            write,
            remove,
        }
    }
}

impl ShellStore for DartStore {
    fn read(&self, name: String) -> StoreCall<StoreEntry> {
        (self.read)(name)
    }

    fn write(&self, name: String, value: String) -> StoreCall<StoreWrite> {
        (self.write)(name, value)
    }

    fn remove(&self, name: String) -> StoreCall<StoreWrite> {
        (self.remove)(name)
    }
}
