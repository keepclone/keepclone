//! The [`Http`] port over `reqwest`, for every target but the browser.
//!
//! It must be awaited inside a tokio runtime with its timer enabled:
//! `reqwest` drives its connections on tokio's reactor, and the phase
//! bounds are tokio's timeouts. Without either it panics.

use std::time::Duration;

use crate::ports::{
    Http, Method, Request, RequestBounds, Response, Unreachable,
};

/// Sends a request as given and reads the whole answer, each phase
/// within its bound. Any status the server answers is a [`Response`];
/// no whole answer in time is [`Unreachable`].
#[derive(Clone, Debug)]
pub struct NativeHttp {
    client: reqwest::Client,
    bounds: RequestBounds,
}

impl Default for NativeHttp {
    /// The adapter a shell uses: [`RequestBounds::default`].
    fn default() -> Self {
        Self::with_bounds(RequestBounds::default())
    }
}

impl NativeHttp {
    pub fn new() -> Self {
        Self::default()
    }

    /// An adapter held to `bounds`; a test shortens them to see one
    /// expire.
    ///
    /// Installs `ring` as the process's rustls provider before building
    /// the client, because `reqwest` is on `rustls-no-provider` and
    /// there is no default to fall back on (ADR-0042). It belongs here
    /// rather than in each shell's start-up: installing twice is not an
    /// error — the second call returns `Err` and is ignored — and a
    /// shell that forgot would find out at the first request, on a
    /// phone, in a panic.
    pub fn with_bounds(bounds: RequestBounds) -> Self {
        let _ = rustls::crypto::ring::default_provider().install_default();
        Self {
            client: client_with(&bounds),
            bounds,
        }
    }

    /// Sends and reads, each phase in its bound: the headers phase
    /// covers the connection and, on an upload, every byte sent.
    async fn exchange(
        &self,
        request: Request,
    ) -> Result<Response, Unreachable> {
        let headers =
            self.bounds.headers_for(request.carries, request.body.len());
        let body = self.bounds.body_for(request.carries);
        let answer = bounded(headers, self.builder(request).send())
            .await
            .ok_or(Unreachable::BeforeHeaders)?;
        let status = answer.status().as_u16();
        let bytes = bounded(body, answer.bytes())
            .await
            .ok_or(Unreachable::AfterHeaders)?;
        Ok(Response {
            status,
            body: bytes.to_vec(),
        })
    }

    fn builder(&self, request: Request) -> reqwest::RequestBuilder {
        let method = match request.method {
            Method::Get => reqwest::Method::GET,
            Method::Post => reqwest::Method::POST,
            Method::Put => reqwest::Method::PUT,
            Method::Delete => reqwest::Method::DELETE,
        };
        let mut builder = self.client.request(method, &request.url);
        for (name, value) in request.headers {
            builder = builder.header(name, value);
        }
        if !request.body.is_empty() {
            builder = builder.body(request.body);
        }
        builder
    }
}

/// A client that gives up connecting after `bounds.connect` and, where
/// the kernel offers it, gives a connection up once its bytes have gone
/// unacknowledged for `bounds.unacknowledged`.
///
/// The second is the only bound that does not grow on a pooled
/// connection that died with a network change: it has no connect phase
/// left, and an upload's headers bound grows with its bytes. It is set
/// on every new socket, so it covers whatever the pool later sends on
/// it. `reqwest` offers
/// it on Android, Linux and Fuchsia only; elsewhere the phase bounds
/// alone hold.
///
/// **The fallback never returns a client without the connect bound.**
/// The builder fails only where `reqwest::Client::new()` panics — a TLS
/// backend or a resolver that cannot start — and neither option adds a
/// way to fail it. So the fallback is that same constructor, and on
/// that path it panics with reqwest's own message, as building the
/// client always has; `workspace.lints` denies `expect`, and the core
/// has no logger to say it more quietly. Were it ever to return, the
/// phase bounds would still cover the connection.
fn client_with(bounds: &RequestBounds) -> reqwest::Client {
    let builder = reqwest::Client::builder().connect_timeout(bounds.connect);
    #[cfg(any(
        target_os = "android",
        target_os = "fuchsia",
        target_os = "linux"
    ))]
    let builder = builder.tcp_user_timeout(bounds.unacknowledged);
    builder.build().unwrap_or_else(|_| reqwest::Client::new())
}

/// `phase` if it answers within `bound`, and `None` if it fails or runs
/// out of time; dropping it closes the connection.
async fn bounded<T>(
    bound: Duration,
    phase: impl Future<Output = Result<T, reqwest::Error>>,
) -> Option<T> {
    tokio::time::timeout(bound, phase).await.ok()?.ok()
}

impl Http for NativeHttp {
    async fn send(&self, request: Request) -> Result<Response, Unreachable> {
        self.exchange(request).await
    }
}
