//! The two things the engine asks of its host: a way to send an HTTP
//! request, and the time. Both are traits used through generics, so a
//! test hands in a fake server and a clock it sets by hand, and a shell
//! the adapter for its platform (Phase C's `reqwest`, F099's browser
//! `fetch`).

/// An HTTP method the wire uses.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Method {
    Get,
    Post,
    Put,
    Delete,
}

/// One request, fully formed: the adapter adds nothing and reads nothing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Request {
    pub method: Method,
    /// The server's base URL joined with the endpoint's path.
    pub url: String,
    pub headers: Vec<(String, String)>,
    /// Empty for a request without a body.
    pub body: Vec<u8>,
}

/// What came back, whatever the status: classifying it is the engine's.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Response {
    pub status: u16,
    pub body: Vec<u8>,
}

/// The server could not be reached, or no answer came back: the expected
/// state of a device offline, never an error to surface.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Unreachable;

/// Sends a request and waits for the whole answer.
///
/// Every status the server answers is a [`Response`]; only a request that
/// got no answer at all — no route, a refused connection, a timeout, a
/// body cut off — is [`Unreachable`].
pub trait Http {
    fn send(
        &self,
        request: Request,
    ) -> impl Future<Output = Result<Response, Unreachable>>;
}

/// The time, in milliseconds since the Unix epoch.
pub trait Clock {
    fn now_millis(&self) -> i64;
}
