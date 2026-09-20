//! The [`Http`] port over `reqwest`, for every target but the browser.
//!
//! It must be awaited inside a tokio runtime: `reqwest` drives its
//! connections on tokio's reactor and panics without one.

use crate::ports::{Http, Method, Request, Response, Unreachable};

/// Sends a request as given and reads the whole answer. Any status the
/// server answers is a [`Response`]; only no answer is [`Unreachable`].
#[derive(Clone, Debug)]
pub struct NativeHttp {
    client: reqwest::Client,
}

impl Default for NativeHttp {
    /// Installs `ring` as the process's rustls provider before building
    /// the client, because `reqwest` is on `rustls-no-provider` and
    /// there is no default to fall back on (ADR-0042).
    ///
    /// It belongs here rather than in each shell's start-up: installing
    /// twice is not an error — the second call returns `Err` and is
    /// ignored — and a shell that forgot would find out at the first
    /// request, on a phone, in a panic.
    fn default() -> Self {
        let _ = rustls::crypto::ring::default_provider().install_default();
        Self {
            client: reqwest::Client::default(),
        }
    }
}

impl NativeHttp {
    pub fn new() -> Self {
        Self::default()
    }
}

impl Http for NativeHttp {
    async fn send(&self, request: Request) -> Result<Response, Unreachable> {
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
        let answer = builder.send().await.map_err(|_| Unreachable)?;
        let status = answer.status().as_u16();
        let body = answer.bytes().await.map_err(|_| Unreachable)?;
        Ok(Response {
            status,
            body: body.to_vec(),
        })
    }
}
