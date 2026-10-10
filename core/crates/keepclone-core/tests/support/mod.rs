//! What the facade's tests share: the secret store a shell would fill,
//! in memory, a database file of its own, and a way to run a future
//! without a runtime.
#![allow(dead_code)]

#[path = "../../../keepclone-storage/tests/support/temporary_database.rs"]
mod temporary_database;

use std::cell::RefCell;
use std::collections::BTreeMap;
use std::pin::pin;
use std::rc::Rc;
use std::task::{Context, Poll, Waker};

use keepclone_core::{Clock, SecureStore, SecureStoreError};
pub use temporary_database::TemporaryDatabase;

/// Runs a future to completion on this thread. Nothing a test hands in
/// here ever waits on a wake-up: the fakes answer at once.
pub fn block_on<F: Future>(future: F) -> F::Output {
    let mut future = pin!(future);
    let mut context = Context::from_waker(Waker::noop());
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
    }
}

/// A clock a test moves by hand; clones share the time.
#[derive(Clone)]
pub struct ManualClock(Rc<std::cell::Cell<i64>>);

impl ManualClock {
    pub fn new() -> Self {
        Self(Rc::new(std::cell::Cell::new(1_700_000_000_000)))
    }

    pub fn advance(&self, millis: i64) {
        self.0.set(self.0.get() + millis);
    }
}

impl Clock for ManualClock {
    fn now_millis(&self) -> i64 {
        self.0.get()
    }
}

/// A database file of its own, removed with its log when the test is
/// done; hold it as long as anything opens the file.
pub fn temporary_database() -> TemporaryDatabase {
    TemporaryDatabase::new("keepclone-core")
}

/// The platform's secret store in memory. Clones share the entries, so
/// a test hands one to the code and keeps one to look at.
#[derive(Clone, Default)]
pub struct FakeSecureStore {
    entries: Rc<RefCell<BTreeMap<String, String>>>,
    refusal: Rc<RefCell<Option<(Refuse, SecureStoreError)>>>,
    /// Reads answered since the refusal was last set.
    reads: Rc<std::cell::Cell<usize>>,
}

/// Which calls a refusing store refuses. A removal counts as a read
/// here: a test that stops one write wants the rest of the sequence to
/// run, and it is the writes that put something where it does not
/// belong.
#[derive(Clone)]
enum Refuse {
    Every,
    Write(String),
    /// Every call once this many reads have been answered.
    AfterReads(usize),
}

impl FakeSecureStore {
    pub fn new() -> Self {
        Self::default()
    }

    /// Makes every call from now on answer `error`, which is how a test
    /// drives a locked keychain.
    pub fn refuse_with(&self, error: SecureStoreError) {
        *self.refusal.borrow_mut() = Some((Refuse::Every, error));
    }

    /// Makes writes of `name` answer `error`, every other call going
    /// through: one failure point in a sequence, rather than all of
    /// them.
    pub fn refuse_writing(&self, name: &str, error: SecureStoreError) {
        *self.refusal.borrow_mut() =
            Some((Refuse::Write(name.to_owned()), error));
    }

    /// Answers the next `answered` reads, then makes every call answer
    /// `error`: a keychain that stops answering part-way through a
    /// sequence of reads.
    pub fn refuse_after_reads(&self, answered: usize, error: SecureStoreError) {
        self.reads.set(0);
        *self.refusal.borrow_mut() =
            Some((Refuse::AfterReads(answered), error));
    }

    /// Answers again, so a test can run the retry after the failure.
    pub fn stop_refusing(&self) {
        *self.refusal.borrow_mut() = None;
    }

    /// What the store holds under `name`, read without a future.
    pub fn peek(&self, name: &str) -> Option<String> {
        self.entries.borrow().get(name).cloned()
    }

    /// An entry a test arranges, written without a future.
    pub fn put(&self, name: &str, value: &str) {
        self.entries
            .borrow_mut()
            .insert(name.to_owned(), value.to_owned());
    }

    /// The names the store holds, in order.
    pub fn names(&self) -> Vec<String> {
        self.entries.borrow().keys().cloned().collect()
    }

    fn refusal(&self, writing: Option<&str>) -> Result<(), SecureStoreError> {
        let refusal = self.refusal.borrow().clone();
        let Some((what, error)) = refusal else {
            return Ok(());
        };
        let refused = match what {
            Refuse::Every => true,
            Refuse::Write(name) => writing == Some(name.as_str()),
            Refuse::AfterReads(answered) => self.reads.get() >= answered,
        };
        match refused {
            true => Err(error),
            false => Ok(()),
        }
    }
}

impl SecureStore for FakeSecureStore {
    async fn read(
        &self,
        name: &str,
    ) -> Result<Option<String>, SecureStoreError> {
        self.refusal(None)?;
        self.reads.set(self.reads.get() + 1);
        Ok(self.peek(name))
    }

    async fn write(
        &self,
        name: &str,
        value: &str,
    ) -> Result<(), SecureStoreError> {
        self.refusal(Some(name))?;
        self.entries
            .borrow_mut()
            .insert(name.to_owned(), value.to_owned());
        Ok(())
    }

    async fn remove(&self, name: &str) -> Result<(), SecureStoreError> {
        self.refusal(None)?;
        self.entries.borrow_mut().remove(name);
        Ok(())
    }
}
