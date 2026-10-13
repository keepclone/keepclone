//! The native adapter's bounds against real sockets on this host: a
//! server that accepts and never answers, one that reads an upload
//! late, one that reads it a little at a time, one that sends its
//! headers and stalls the body, one that sends a picture slowly and
//! keeps moving or stops, one whose accept queue is full, a port nothing
//! listens on, one that answers a TLS handshake in plain text; and a
//! whole pass over the adapter pointed at the silent one. The kernel's
//! limit on unacknowledged bytes is seen only where the adapter sets
//! it: on Android, Linux and Fuchsia.
#![allow(clippy::unwrap_used)]

mod support;

use std::time::{Duration, Instant};

use keepclone_crypto::keyring::Keyring;
use keepclone_storage::Storage;
use keepclone_sync::{
    BodyBound, Carries, Http, Method, NativeHttp, PassOutcome, Request,
    RequestBounds, SyncConfig, SyncEngine, Unreachable,
};
use support::ManualClock;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpSocket, TcpStream};

/// Longer than any bound a test sets, and short of a hang: a test that
/// reaches it has failed.
const GIVE_UP: Duration = Duration::from_secs(15);

/// Every bound short, the picture's longer than the rest, so a test
/// sees which phase took which.
const SHORT: RequestBounds = RequestBounds {
    connect: Duration::from_millis(300),
    headers: Duration::from_millis(300),
    body: Duration::from_millis(300),
    picture: Duration::from_secs(5),
    no_progress: Duration::from_millis(300),
    slowest_upload_bytes_per_second: 16 * 1024 * 1024,
    unacknowledged: GIVE_UP,
};

/// The picture's bound short and the upload floor low, scaled down from
/// the real figures, so [`UPLOAD`] is waited for longer than the fixed
/// bound: [`GROWN`].
const GROWING: RequestBounds = RequestBounds {
    picture: Duration::from_millis(300),
    slowest_upload_bytes_per_second: 128 * 1024,
    ..SHORT
};

/// An upload's body in the growing tests.
const UPLOAD: usize = 256 * 1024;

/// What [`GROWING`] waits for [`UPLOAD`]: its bytes at the floor rate.
const GROWN: Duration = Duration::from_secs(2);

/// Sends within [`GIVE_UP`], and says how long it took.
async fn timed_send(
    request: Request,
) -> (Result<keepclone_sync::Response, Unreachable>, Duration) {
    timed_send_within(SHORT, request).await
}

async fn timed_send_within(
    bounds: RequestBounds,
    request: Request,
) -> (Result<keepclone_sync::Response, Unreachable>, Duration) {
    let http = NativeHttp::with_bounds(bounds);
    let started = Instant::now();
    let answer = tokio::time::timeout(GIVE_UP, http.send(request))
        .await
        .unwrap_or_else(|_| panic!("still waiting after {GIVE_UP:?}"));
    (answer, started.elapsed())
}

fn request(
    url: &str,
    method: Method,
    body: Vec<u8>,
    carries: Carries,
) -> Request {
    Request {
        method,
        url: url.to_owned(),
        headers: Vec::new(),
        body,
        carries,
    }
}

/// Accepts every connection and hands each to `serve` on its own task.
async fn server<F, R>(serve: F) -> String
where
    F: Fn(TcpStream) -> R + Send + 'static,
    R: Future<Output = ()> + Send + 'static,
{
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move {
        loop {
            let (socket, _) = listener.accept().await.unwrap();
            tokio::spawn(serve(socket));
        }
    });
    format!("http://{address}")
}

/// Holds the connection open and never writes a byte.
async fn never_answer(socket: TcpStream) {
    tokio::time::sleep(GIVE_UP * 2).await;
    drop(socket);
}

/// Reads one request, head and body, as its `Content-Length` says.
async fn read_request(socket: &mut TcpStream) {
    read_request_pausing(socket, Duration::ZERO).await;
}

/// Reads one request as [`read_request`] does, pausing `pause` after
/// each read of the body: a link that is slow and keeps moving.
async fn read_request_pausing(socket: &mut TcpStream, pause: Duration) {
    let mut read = Vec::new();
    let mut buffer = [0u8; 64 * 1024];
    let head_end = loop {
        let count = socket.read(&mut buffer).await.unwrap();
        read.extend_from_slice(&buffer[..count]);
        if let Some(at) = read.windows(4).position(|w| w == b"\r\n\r\n") {
            break at + 4;
        }
    };
    let head = String::from_utf8_lossy(&read[..head_end]).to_lowercase();
    let length: usize = head
        .lines()
        .find_map(|line| line.strip_prefix("content-length:"))
        .map_or(0, |value| value.trim().parse().unwrap());
    let mut body_read = read.len() - head_end;
    while body_read < length {
        body_read += socket.read(&mut buffer).await.unwrap();
        if !pause.is_zero() {
            tokio::time::sleep(pause).await;
        }
    }
}

#[tokio::test]
async fn a_server_that_never_answers_is_unreachable_within_the_bound() {
    let url = server(never_answer).await;

    let (answer, took) =
        timed_send(request(&url, Method::Get, Vec::new(), Carries::Nothing))
            .await;

    assert_eq!(answer, Err(Unreachable::BeforeHeaders));
    assert!(took < Duration::from_secs(2), "took {took:?}");
}

/// The server takes longer than the headers bound before it reads the
/// upload, so the client is still sending when that bound would expire.
#[tokio::test]
async fn an_upload_still_sending_is_not_cut_by_the_headers_bound() {
    let url = server(|mut socket| async move {
        tokio::time::sleep(SHORT.headers * 3).await;
        read_request(&mut socket).await;
        let answer = b"HTTP/1.1 201 Created\r\ncontent-length: 0\r\n\r\n";
        socket.write_all(answer).await.unwrap();
        tokio::time::sleep(GIVE_UP).await;
    })
    .await;
    let picture = vec![7u8; 8 * 1024 * 1024];

    let (upload, _) = timed_send(request(
        &url,
        Method::Put,
        picture.clone(),
        Carries::Upload,
    ))
    .await;
    let (short, _) =
        timed_send(request(&url, Method::Put, picture, Carries::Nothing)).await;

    assert_eq!(upload.unwrap().status, 201);
    assert_eq!(short, Err(Unreachable::BeforeHeaders));
}

/// Takes the upload after longer than the fixed picture bound and
/// sooner than the grown one: a link slower than the bound allows and
/// faster than the floor.
async fn take_the_upload_late(mut socket: TcpStream) {
    tokio::time::sleep(GROWING.picture * 3).await;
    read_request(&mut socket).await;
    let answer = b"HTTP/1.1 201 Created\r\ncontent-length: 0\r\n\r\n";
    socket.write_all(answer).await.unwrap();
    tokio::time::sleep(GIVE_UP).await;
}

#[tokio::test]
async fn an_upload_slower_than_the_fixed_bound_and_above_the_floor_finishes() {
    let url = server(take_the_upload_late).await;
    let fixed = RequestBounds {
        slowest_upload_bytes_per_second: 0,
        ..GROWING
    };
    let upload =
        || request(&url, Method::Put, vec![7u8; UPLOAD], Carries::Upload);

    let (grown, _) = timed_send_within(GROWING, upload()).await;
    let (not_grown, _) = timed_send_within(fixed, upload()).await;

    assert_eq!(grown.unwrap().status, 201);
    assert_eq!(not_grown, Err(Unreachable::BeforeHeaders));
}

#[tokio::test]
async fn an_upload_slower_than_the_floor_is_unreachable_within_the_grown_bound()
{
    let url = server(never_answer).await;

    let (answer, took) = timed_send_within(
        GROWING,
        request(&url, Method::Put, vec![7u8; UPLOAD], Carries::Upload),
    )
    .await;

    assert_eq!(answer, Err(Unreachable::BeforeHeaders));
    assert!(took >= GROWN, "took {took:?}");
    assert!(took < GROWN + Duration::from_secs(2), "took {took:?}");
}

#[test]
fn an_uploads_headers_bound_is_its_bytes_at_the_floor_or_the_picture_bound() {
    let bounds = RequestBounds::default();

    let small = bounds.headers_for(Carries::Upload, 100 * 1024);
    let large = bounds.headers_for(Carries::Upload, 10 * 1024 * 1024);
    let download = bounds.headers_for(Carries::Download, 10 * 1024 * 1024);

    assert_eq!(small, bounds.picture);
    assert_eq!(large, Duration::from_secs(640));
    assert_eq!(download, bounds.headers);
    assert_eq!(GROWING.headers_for(Carries::Upload, UPLOAD), GROWN);
}

/// The kernel's limit short and an upload's headers bound ten times
/// longer, so a test sees which of the two ended the upload.
#[cfg(any(target_os = "android", target_os = "fuchsia", target_os = "linux"))]
const WATCHED: RequestBounds = RequestBounds {
    picture: Duration::from_secs(10),
    unacknowledged: Duration::from_secs(1),
    ..SHORT
};

/// The server accepts and never reads, so once both sockets' buffers
/// are full nothing more of the upload is acknowledged, as on a
/// connection that died under it.
#[cfg(any(target_os = "android", target_os = "fuchsia", target_os = "linux"))]
#[tokio::test]
async fn an_upload_whose_bytes_go_unacknowledged_ends_within_the_limit() {
    let url = server(never_answer).await;
    let picture = vec![7u8; 16 * 1024 * 1024];

    let (answer, took) = timed_send_within(
        WATCHED,
        request(&url, Method::Put, picture, Carries::Upload),
    )
    .await;

    assert_eq!(answer, Err(Unreachable::BeforeHeaders));
    assert!(took < WATCHED.unacknowledged * 4, "took {took:?}");
}

/// The server reads the upload a little at a time, so its bytes are
/// acknowledged throughout and it takes several times the limit in all.
#[cfg(any(target_os = "android", target_os = "fuchsia", target_os = "linux"))]
#[tokio::test]
async fn an_upload_that_keeps_moving_outlasts_the_limit_and_finishes() {
    let url = server(|mut socket| async move {
        read_request_pausing(&mut socket, Duration::from_millis(50)).await;
        let answer = b"HTTP/1.1 201 Created\r\ncontent-length: 0\r\n\r\n";
        socket.write_all(answer).await.unwrap();
        tokio::time::sleep(GIVE_UP).await;
    })
    .await;
    let picture = vec![7u8; 4 * 1024 * 1024];

    let (answer, took) = timed_send_within(
        WATCHED,
        request(&url, Method::Put, picture, Carries::Upload),
    )
    .await;

    assert_eq!(answer.unwrap().status, 201);
    assert!(took > WATCHED.unacknowledged * 2, "took {took:?}");
}

#[test]
fn a_connection_is_given_up_after_thirty_seconds_unacknowledged() {
    let bounds = RequestBounds::default();

    assert_eq!(bounds.unacknowledged, Duration::from_secs(30));
}

/// The fixed picture bound short, scaled down from its real 2 minutes,
/// so a download that keeps moving, a piece every [`STEADY_GAP`],
/// outlasts it many times over: no fixed bound may cut it.
const DOWNLOADING: RequestBounds = RequestBounds {
    picture: Duration::from_millis(500),
    ..SHORT
};

/// The time between two pieces of a body that keeps moving: well inside
/// every short bound.
const STEADY_GAP: Duration = Duration::from_millis(50);

/// One way a server sends a picture's body: the length its head states,
/// and that many pieces of that size, one every [`STEADY_GAP`].
#[derive(Clone, Copy)]
struct Body {
    stated: usize,
    pieces: usize,
    piece: usize,
}

impl Body {
    /// Every byte its head states.
    const fn whole(pieces: usize, piece: usize) -> Self {
        Self {
            stated: pieces * piece,
            pieces,
            piece,
        }
    }

    /// How long its pieces take to go out.
    fn arriving_for(self) -> Duration {
        STEADY_GAP * u32::try_from(self.pieces).unwrap()
    }
}

/// Answers 200 with `body`, a piece at a time, and then holds the
/// connection open: a link that is slow and keeps moving, or one that
/// stops once it has sent fewer bytes than it stated.
async fn answer_slowly(mut socket: TcpStream, body: Body) {
    socket.set_nodelay(true).unwrap();
    read_request(&mut socket).await;
    let head =
        format!("HTTP/1.1 200 OK\r\ncontent-length: {}\r\n\r\n", body.stated);
    socket.write_all(head.as_bytes()).await.unwrap();
    for _ in 0..body.pieces {
        tokio::time::sleep(STEADY_GAP).await;
        socket.write_all(&vec![7u8; body.piece]).await.unwrap();
    }
    tokio::time::sleep(GIVE_UP * 2).await;
}

/// A download of `body` under `bounds`.
async fn download_of(
    bounds: RequestBounds,
    body: Body,
) -> (Result<keepclone_sync::Response, Unreachable>, Duration) {
    let url = server(move |socket| answer_slowly(socket, body)).await;
    timed_send_within(
        bounds,
        request(&url, Method::Get, Vec::new(), Carries::Download),
    )
    .await
}

/// 10 MiB under 85 kB/s, scaled: three times the fixed bound, in small
/// pieces that never stop for long.
#[tokio::test]
async fn a_download_slower_than_the_fixed_bound_that_keeps_moving_completes() {
    let body = Body::whole(30, 1024);

    let (answer, took) = download_of(DOWNLOADING, body).await;

    assert_eq!(answer.unwrap().body.len(), body.stated);
    assert!(took > DOWNLOADING.picture * 2, "took {took:?}");
}

/// 50 MiB on a 10 MiB cap, scaled: at the rate the fixed bound holds ten
/// pieces in, fifty pieces. Nothing is sized for the cap.
#[tokio::test]
async fn a_download_five_times_the_cap_at_the_same_rate_completes() {
    let fits_the_fixed_bound = Body::whole(10, 64 * 1024);
    let body = Body::whole(fits_the_fixed_bound.pieces * 5, 64 * 1024);

    let (answer, _) = download_of(DOWNLOADING, body).await;

    assert!(fits_the_fixed_bound.arriving_for() <= DOWNLOADING.picture);
    assert_eq!(answer.unwrap().body.len(), body.stated);
}

/// The window runs from the last byte, not from the headers: a body
/// that came for longer than the window and then stopped ends one
/// window after it stopped.
#[tokio::test]
async fn a_download_that_stops_ends_one_window_after_its_last_byte() {
    let came = Body::whole(20, 1024);
    let body = Body {
        stated: came.stated * 2,
        ..came
    };
    let stopped_at = body.arriving_for();
    let window = DOWNLOADING.no_progress;

    let (answer, took) = download_of(DOWNLOADING, body).await;

    assert!(stopped_at > window * 2);
    assert_eq!(answer, Err(Unreachable::AfterHeaders));
    assert!(took >= stopped_at + window, "took {took:?}");
    assert!(took < stopped_at + window * 3, "took {took:?}");
}

#[tokio::test]
async fn a_download_whose_body_never_starts_ends_within_the_window() {
    let body = Body {
        stated: 1000,
        pieces: 0,
        piece: 0,
    };
    let window = DOWNLOADING.no_progress;

    let (answer, took) = download_of(DOWNLOADING, body).await;

    assert_eq!(answer, Err(Unreachable::AfterHeaders));
    assert!(took >= window, "took {took:?}");
    assert!(took < window * 3, "took {took:?}");
}

#[test]
fn a_download_is_bounded_by_thirty_seconds_without_a_byte_and_no_whole() {
    let bounds = RequestBounds::default();

    let download = bounds.body_for(Carries::Download);
    let record = bounds.body_for(Carries::Nothing);
    let upload = bounds.body_for(Carries::Upload);

    assert_eq!(download, BodyBound::EachRead(Duration::from_secs(30)));
    assert_eq!(record, BodyBound::Whole(Duration::from_secs(20)));
    assert_eq!(upload, BodyBound::Whole(Duration::from_secs(20)));
}

#[tokio::test]
async fn a_body_that_stalls_after_its_headers_is_unreachable_after_them() {
    let url = server(|mut socket| async move {
        read_request(&mut socket).await;
        let head = b"HTTP/1.1 200 OK\r\ncontent-length: 1000\r\n\r\nsome";
        socket.write_all(head).await.unwrap();
        tokio::time::sleep(GIVE_UP * 2).await;
    })
    .await;

    let (answer, took) =
        timed_send(request(&url, Method::Get, Vec::new(), Carries::Nothing))
            .await;

    assert_eq!(answer, Err(Unreachable::AfterHeaders));
    assert!(took < Duration::from_secs(2), "took {took:?}");
}

/// A listener whose accept queue is full drops every further SYN, as a
/// route that has gone away swallows it: the connection never forms.
#[tokio::test]
async fn an_upload_to_a_route_that_never_connects_ends_within_the_connect_bound()
 {
    let socket = TcpSocket::new_v4().unwrap();
    socket.bind("127.0.0.1:0".parse().unwrap()).unwrap();
    let listener = socket.listen(1).unwrap();
    let address = listener.local_addr().unwrap();
    let mut queued = Vec::new();
    while let Ok(Ok(stream)) =
        tokio::time::timeout(SHORT.connect, TcpStream::connect(address)).await
    {
        queued.push(stream);
    }
    let url = format!("http://{address}");

    let (answer, took) =
        timed_send(request(&url, Method::Put, vec![7u8; 16], Carries::Upload))
            .await;

    assert_eq!(answer, Err(Unreachable::NotConnected));
    assert!(took < Duration::from_secs(2), "took {took:?}");
    drop((listener, queued));
}

/// Nothing listens on the port, so the host refuses the connection: the
/// server never saw the request, which a push reads differently from a
/// server that accepted and then said nothing
/// ([`a_server_that_never_answers_is_unreachable_within_the_bound`]).
#[tokio::test]
async fn a_refused_connection_is_one_never_made() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    drop(listener);
    let url = format!("http://{address}");

    let (answer, _) = timed_send(request(
        &url,
        Method::Post,
        vec![7u8; 16],
        Carries::Nothing,
    ))
    .await;

    assert_eq!(answer, Err(Unreachable::NotConnected));
}

/// The host answers in plain text where a TLS handshake was asked for:
/// the connection never forms, so the request never went out.
#[tokio::test]
async fn a_failed_tls_handshake_is_a_connection_never_made() {
    let url = server(|mut socket| async move {
        let answer = b"HTTP/1.1 200 OK\r\ncontent-length: 0\r\n\r\n";
        socket.write_all(answer).await.unwrap();
        tokio::time::sleep(GIVE_UP).await;
    })
    .await
    .replace("http://", "https://");

    let (answer, _) = timed_send(request(
        &url,
        Method::Post,
        vec![7u8; 16],
        Carries::Nothing,
    ))
    .await;

    assert_eq!(answer, Err(Unreachable::NotConnected));
}

#[tokio::test]
async fn a_pass_against_a_server_that_never_answers_ends_unreachable() {
    let url = server(never_answer).await;
    let storage = Storage::open(":memory:").unwrap();
    let config = SyncConfig {
        base_url: url,
        token: "device-token".to_owned(),
        app_version: "1.0.0".to_owned(),
        cadence_millis: SyncConfig::DEFAULT_CADENCE_MILLIS,
        keeps_every_attachment: true,
    };
    let keyring = Keyring::generate().unwrap();
    let http = NativeHttp::with_bounds(SHORT);
    let mut engine =
        SyncEngine::new(storage, keyring, config, http, ManualClock::new())
            .unwrap();

    let started = Instant::now();
    let ended = tokio::time::timeout(GIVE_UP, engine.sync_pass())
        .await
        .unwrap_or_else(|_| panic!("a pass still held after {GIVE_UP:?}"));
    let took = started.elapsed();

    assert_eq!(ended.unwrap(), PassOutcome::Unreachable);
    assert!(took < Duration::from_secs(2), "took {took:?}");
    println!("a pass against a silent server took {took:?}");
}
