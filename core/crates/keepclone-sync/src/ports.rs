//! The two things the engine asks of its host: a way to send an HTTP
//! request, and the time. Both are traits used through generics, so a
//! test hands in a fake server and a clock it sets by hand, and a shell
//! the adapter for its platform (Phase C's `reqwest`, F099's browser
//! `fetch`).

use std::time::Duration;

/// An HTTP method the wire uses.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Method {
    Get,
    Post,
    Put,
    Delete,
}

/// One request, fully formed: the adapter adds nothing and reads nothing
/// but which of its phases may take a picture's time.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Request {
    pub method: Method,
    /// The server's base URL joined with the endpoint's path.
    pub url: String,
    pub headers: Vec<(String, String)>,
    /// Empty for a request without a body.
    pub body: Vec<u8>,
    pub carries: Carries,
}

/// Which phase of a request, if any, moves a picture's bytes, and so
/// takes a picture's bound instead of the short one.
///
/// Said by whoever builds the request, because a blob `GET` and a
/// record `GET` look alike to an adapter that does not read the path.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Carries {
    /// Every record call and every account call: both phases short.
    Nothing,
    /// A blob `PUT`: its bytes go out before the status can come back,
    /// so the long bound is on the headers phase.
    Upload,
    /// A blob `GET`: the server has answered by the time the bytes
    /// come, so the body phase is bounded by its progress alone,
    /// [`RequestBounds::no_progress`].
    Download,
}

/// How the body of one answer is bounded once its headers are in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BodyBound {
    /// The whole body within this, however it arrives.
    Whole(Duration),
    /// Each read within this of the one before, and the whole body
    /// unbounded: a body that keeps arriving is waited for however long
    /// it takes, and one that stops ends this long after its last byte.
    EachRead(Duration),
}

/// How long each phase of one request may take before it is given up
/// as [`Unreachable`]: the connection, the wait for the status and
/// headers, and the read of the body.
///
/// The figures are here and every target's adapter enforces the phase
/// bounds with its own timer, because only an adapter sees where the
/// headers end: tokio's natively, an `AbortController` beside `fetch` in
/// a browser. [`RequestBounds::unacknowledged`] is the exception: the
/// kernel enforces it, where the platform lets the adapter ask. A bound
/// that expires keeps nothing: the request is dropped, and a picture
/// goes again whole on a later pass.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RequestBounds {
    /// Reaching the server. Shorter than an upload's headers phase, so
    /// a route that swallows the connection fails as fast on an upload
    /// as on anything else.
    pub connect: Duration,
    /// From sending to the status and headers: connect, TLS, the
    /// request, the server thinking. Nothing in it grows with the size
    /// of the answer.
    pub headers: Duration,
    /// Reading the body once the headers are in: a large pull page on a
    /// slow link is slow, not broken.
    pub body: Duration,
    /// The floor of an upload's headers phase, 10 MiB at about 85 kB/s:
    /// its bound grows past it with its bytes. A download does not read
    /// it.
    pub picture: Duration,
    /// How long a download's body may go without a byte before it is
    /// given up, however long it has been arriving. No bound grows with
    /// a picture's size, so a picture at any cap the server sets is
    /// waited for while it keeps coming, and a body that stopped ends
    /// this long after its last byte.
    pub no_progress: Duration,
    /// The slowest link an upload is still waited for on, in bytes a
    /// second: an upload's headers phase is at least its body at this
    /// rate. A picture on a link slower than the fixed bound allows
    /// would otherwise be the oldest owed one on every pass, spend the
    /// bound each time and go up never, with every picture behind it.
    pub slowest_upload_bytes_per_second: u64,
    /// How long bytes sent may go unacknowledged by the server's machine
    /// before the connection is given up, whatever phase it is in. It
    /// ends an upload on a connection that died with a network change
    /// within this, not within the upload's grown bound; an upload that
    /// keeps moving is acknowledged and never reaches it.
    ///
    /// Enforced by the kernel (`TCP_USER_TIMEOUT`) on Android, Linux and
    /// Fuchsia only, the systems the native adapter's `reqwest` sets it
    /// on. Elsewhere natively (iOS, macOS, Windows), and in the browser,
    /// where `fetch` sets no socket option, nothing reads it and the
    /// phase bounds alone hold.
    pub unacknowledged: Duration,
}

impl Default for RequestBounds {
    /// The old client's figures (`api_timeouts.dart`), taken without a
    /// measurement of their own, and a connect bound equal to the
    /// headers one. The upload floor is chosen, not measured: 16 KiB/s,
    /// so 10 MiB is waited for about 11 minutes, which costs a person
    /// nothing while the pass waits without holding the core. The
    /// unacknowledged limit is `reqwest`'s own default, 30 s, chosen
    /// rather than measured. A download's 30 s without a byte is chosen
    /// too: long enough that a radio handing over or a few TCP
    /// retransmits do not cut a picture that would resume, and short
    /// enough that a dead connection costs the transfer half a minute.
    fn default() -> Self {
        Self {
            connect: Duration::from_secs(10),
            headers: Duration::from_secs(10),
            body: Duration::from_secs(20),
            picture: Duration::from_secs(120),
            no_progress: Duration::from_secs(30),
            slowest_upload_bytes_per_second: 16 * 1024,
            unacknowledged: Duration::from_secs(30),
        }
    }
}

impl RequestBounds {
    /// How long the status and headers may take for this request.
    ///
    /// An upload sends every byte of `body_length` inside this phase, so
    /// its bound is the larger of [`RequestBounds::picture`] and the
    /// body at [`RequestBounds::slowest_upload_bytes_per_second`].
    pub fn headers_for(
        &self,
        carries: Carries,
        body_length: usize,
    ) -> Duration {
        match carries {
            Carries::Upload => {
                self.picture.max(self.upload_at_floor(body_length))
            }
            Carries::Nothing | Carries::Download => self.headers,
        }
    }

    /// How long `body_length` bytes take at the slowest upload rate. A
    /// rate of zero grows nothing, and leaves the fixed bound.
    fn upload_at_floor(&self, body_length: usize) -> Duration {
        let bytes = u64::try_from(body_length).unwrap_or(u64::MAX);
        let millis = bytes
            .saturating_mul(1_000)
            .checked_div(self.slowest_upload_bytes_per_second)
            .unwrap_or(0);
        Duration::from_millis(millis)
    }

    /// How the body is bounded once the headers are in: a download's by
    /// its progress, [`RequestBounds::no_progress`] between reads; every
    /// other body whole, within [`RequestBounds::body`].
    pub fn body_for(&self, carries: Carries) -> BodyBound {
        match carries {
            Carries::Download => BodyBound::EachRead(self.no_progress),
            Carries::Nothing | Carries::Upload => BodyBound::Whole(self.body),
        }
    }
}

/// What came back, whatever the status: classifying it is the engine's.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Response {
    pub status: u16,
    pub body: Vec<u8>,
}

/// The server could not be reached, or no whole answer came back: the
/// expected state of a device offline, never an error to surface.
///
/// Which side of the headers it failed on is the one thing a caller can
/// act on: a body that stalled reached a server that answered, so the
/// failure is about what was asked for; no headers is about the route.
/// No connection at all says one thing more — the server cannot have
/// read the request — which only a push acts on (`push.rs`); every
/// other caller reads [`Unreachable::NotConnected`] as it reads
/// [`Unreachable::BeforeHeaders`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Unreachable {
    /// No connection was made: no route, a refused connection, a TLS
    /// handshake that failed, the connect bound expired. Nothing of the
    /// request reached the server.
    NotConnected,
    /// No status came back from a connection that was made, or may have
    /// been: a bound that expired before the headers. The server may
    /// have read the request and acted on it.
    BeforeHeaders,
    /// The status and headers came back and the body did not: cut off,
    /// or stalled past its bound.
    AfterHeaders,
}

/// Sends a request and waits for the whole answer, within the bounds
/// the adapter was built with.
///
/// Every status the server answers is a [`Response`]; only a request that
/// got no whole answer — no route, a refused connection, a bound that
/// expired, a body cut off — is [`Unreachable`].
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
