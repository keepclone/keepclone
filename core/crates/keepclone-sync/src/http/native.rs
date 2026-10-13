//! The [`Http`] port over `reqwest`, for every target but the browser.
//!
//! It must be awaited inside a tokio runtime with its timer enabled:
//! `reqwest` drives its connections on tokio's reactor, and the phase
//! bounds are tokio's timeouts. Without either it panics.

use std::time::Duration;

use crate::ports::{
    BodyBound, Http, Method, Request, RequestBounds, Response, Unreachable,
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
    /// covers the connection and, on an upload, every byte sent; a
    /// download's body is read as it arrives, each read in its bound.
    ///
    /// **A connect error is [`Unreachable::NotConnected`]**: reqwest
    /// says so of a connection that never formed — refused, no route, a
    /// TLS handshake that failed, the connect bound expired — and a push
    /// reads it as a request the server never saw. Any other failure
    /// before the headers, the headers bound expiring mid-connect
    /// included, is [`Unreachable::BeforeHeaders`]: "may have been read"
    /// is the safe side of that line.
    async fn exchange(
        &self,
        request: Request,
    ) -> Result<Response, Unreachable> {
        let headers =
            self.bounds.headers_for(request.carries, request.body.len());
        let body_bound = self.bounds.body_for(request.carries);
        let sent = tokio::time::timeout(headers, self.builder(request).send());
        let answer = match sent.await {
            Ok(Ok(answer)) => answer,
            Ok(Err(error)) if error.is_connect() => {
                return Err(Unreachable::NotConnected);
            }
            Ok(Err(_)) | Err(_) => return Err(Unreachable::BeforeHeaders),
        };
        let status = answer.status().as_u16();
        let body = read_body(body_bound, answer)
            .await
            .ok_or(Unreachable::AfterHeaders)?;
        Ok(Response { status, body })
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
/// **It follows no redirect.** reqwest's default follows up to ten, a
/// move from `https://` to `http://` among them, and replays the body
/// on a 307 or 308: the API key `POST /auth/enrol` carries would cross
/// in clear though the person typed `https://` (ADR-0044). The API
/// never redirects, so a redirect comes back as the answer it is, and a
/// caller reads it as one it did not expect.
///
/// **The fallback never returns a client without these settings.** The
/// builder fails only where `reqwest::Client::new()` panics — a TLS
/// backend or a resolver that cannot start — and none of the options
/// adds a way to fail it: the redirect policy is only stored. So the
/// fallback is that same constructor, and on that path it panics with
/// reqwest's own message, as building the client always has;
/// `workspace.lints` denies `expect`, and the core has no logger to say
/// it more quietly. It never hands back a client that follows a
/// redirect.
fn client_with(bounds: &RequestBounds) -> reqwest::Client {
    let builder = reqwest::Client::builder()
        .connect_timeout(bounds.connect)
        .redirect(reqwest::redirect::Policy::none());
    #[cfg(any(
        target_os = "android",
        target_os = "fuchsia",
        target_os = "linux"
    ))]
    let builder = builder.tcp_user_timeout(bounds.unacknowledged);
    builder.build().unwrap_or_else(|_| reqwest::Client::new())
}

/// The whole body under `bound`, and `None` if a read fails or the
/// bound runs out.
async fn read_body(
    bound: BodyBound,
    answer: reqwest::Response,
) -> Option<Vec<u8>> {
    match bound {
        BodyBound::Whole(whole) => bounded(whole, answer.bytes())
            .await
            .map(|bytes| bytes.to_vec()),
        BodyBound::EachRead(each) => read_while_moving(each, answer).await,
    }
}

/// The body as it arrives, each read within `each` of the one before.
///
/// **The buffer grows by what came, never by the length the answer
/// states**: a `Content-Length` is the server's to say, and a large one
/// would otherwise be allocated before a byte had come.
async fn read_while_moving(
    each: Duration,
    mut answer: reqwest::Response,
) -> Option<Vec<u8>> {
    let mut body = Vec::new();
    while let Some(piece) = bounded(each, answer.chunk()).await? {
        body.extend_from_slice(&piece);
    }
    Some(body)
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
