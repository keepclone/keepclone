//! A shell's upload mover, written by hand: it holds the orders the core
//! hands out, sends each as the request the order describes through any
//! `Http` port — the fake server in these tests — and hands back what
//! came, unread, as a shell's sender would.
//!
//! It keeps the mover's contract the order states: the body is read from
//! the order's file, the `Authorization` value is revealed only where the
//! request is made, no redirect is followed and nothing is retried.
#![allow(dead_code)]
#![allow(clippy::unwrap_used)]

use std::fs;
use std::path::{Path, PathBuf};
use std::process;
use std::sync::atomic::{AtomicUsize, Ordering};

use keepclone_core::application::{
    CancelledUploads, Command, CoreEvent, HeldUpload, UploadAnswer,
    UploadMover, UploadOrder,
};
use keepclone_sync::{Carries, Http, Method, Request};

/// The orders a shell holds, in the order they were handed out.
pub struct FakeMover<H> {
    http: H,
    orders: Vec<UploadOrder>,
}

impl<H: Http> FakeMover<H> {
    pub fn new(http: H) -> Self {
        Self {
            http,
            orders: Vec::new(),
        }
    }

    /// Takes in what the core said among `events`: every order handed
    /// out, and every cancel.
    pub fn hear(&mut self, events: &[CoreEvent]) {
        for event in events {
            match event {
                CoreEvent::UploadsOrdered { orders } => {
                    for order in orders {
                        self.forget(&order.address);
                        self.orders.push(order.clone());
                    }
                }
                CoreEvent::UploadsCancelled { cancelled } => {
                    self.drop_cancelled(cancelled);
                }
                _ => {}
            }
        }
    }

    /// The addresses of the orders held, in the order handed out.
    pub fn holds(&self) -> Vec<String> {
        self.orders
            .iter()
            .map(|order| order.address.clone())
            .collect()
    }

    /// The order held for `address`; panics where none is.
    pub fn order(&self, address: &str) -> &UploadOrder {
        self.orders
            .iter()
            .find(|order| order.address == address)
            .unwrap_or_else(|| panic!("no order is held for {address}"))
    }

    /// Lets go of the order for `address`: what a shell does once the
    /// core answered its answer `Done`.
    pub fn forget(&mut self, address: &str) {
        self.orders.retain(|order| order.address != address);
    }

    /// The start report: every order held, with no answer kept.
    pub fn report(&self) -> Command {
        self.report_with(Vec::new())
    }

    /// The start report, with an answer kept for some of the orders.
    pub fn report_with(&self, kept: Vec<(String, UploadAnswer)>) -> Command {
        let held = self
            .orders
            .iter()
            .map(|order| HeldUpload {
                address: order.address.clone(),
                answer: kept
                    .iter()
                    .find(|(address, _)| *address == order.address)
                    .map(|(_, answer)| answer.clone()),
            })
            .collect();
        Command::UploadsHeld { held }
    }

    /// Sends the order held for `address`, and what came back, unread.
    pub async fn send(&self, address: &str) -> UploadAnswer {
        let request = request_of(self.order(address));
        match self.http.send(request).await {
            Ok(response) => UploadAnswer::Response {
                status: response.status,
                body: response.body,
            },
            Err(keepclone_sync::Unreachable::NotConnected) => {
                UploadAnswer::NotConnected
            }
            Err(keepclone_sync::Unreachable::BeforeHeaders) => {
                UploadAnswer::BeforeHeaders
            }
            Err(keepclone_sync::Unreachable::AfterHeaders) => {
                UploadAnswer::AfterHeaders
            }
        }
    }

    fn drop_cancelled(&mut self, cancelled: &CancelledUploads) {
        match cancelled {
            CancelledUploads::Every => self.orders.clear(),
            CancelledUploads::Listed { addresses } => {
                self.orders
                    .retain(|order| !addresses.contains(&order.address));
            }
        }
    }
}

/// The request an order describes, its body read from its file and its
/// `Authorization` revealed here, where the request is made.
pub fn request_of(order: &UploadOrder) -> Request {
    let mut headers = vec![(
        "Authorization".to_owned(),
        order.authorization.reveal().to_owned(),
    )];
    for header in &order.headers {
        headers.push((header.name.clone(), header.value.clone()));
    }
    Request {
        method: Method::Put,
        url: order.url.clone(),
        headers,
        body: fs::read(&order.file_path).unwrap(),
        carries: Carries::Upload,
    }
}

/// A directory of its own for one test's file copies, removed with
/// everything in it when the test is done.
pub struct CopyDirectory(PathBuf);

impl CopyDirectory {
    pub fn new() -> Self {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let next = NEXT.fetch_add(1, Ordering::Relaxed);
        let name = format!("keepclone-copies-{}-{next}", process::id());
        let path = std::env::temp_dir().join(name);
        let _ = fs::remove_dir_all(&path);
        Self(path)
    }

    pub fn path(&self) -> &Path {
        &self.0
    }

    /// The shell's mover, writing its file copies here.
    pub fn mover(&self) -> UploadMover {
        UploadMover::Shell {
            directory: self.0.to_string_lossy().into_owned(),
        }
    }

    /// The names of the files in it, in order; none when it is not
    /// there.
    pub fn files(&self) -> Vec<String> {
        let Ok(entries) = fs::read_dir(&self.0) else {
            return Vec::new();
        };
        let mut names: Vec<String> = entries
            .flatten()
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        names
    }
}

impl Drop for CopyDirectory {
    /// A test that put a file where the directory goes removes the file.
    fn drop(&mut self) {
        if fs::remove_dir_all(&self.0).is_err() {
            let _ = fs::remove_file(&self.0);
        }
    }
}
