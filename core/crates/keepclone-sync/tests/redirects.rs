//! The native adapter follows no redirect, against real sockets on this
//! host (ADR-0044). reqwest's default would follow a move from
//! `https://` to `http://` and replay a 307's body, which at enrolment
//! holds the API key.
//!
//! Both listeners are plain `http://`, because the tests have no TLS
//! server; a client that follows no redirect follows none from
//! `https://` to `http://` either.
#![allow(clippy::unwrap_used)]

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use keepclone_sync::{Carries, Http, Method, NativeHttp, Request};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

/// Short of a hang: a test that reaches it has failed.
const GIVE_UP: Duration = Duration::from_secs(15);

/// How long the second listener is watched for a connection after the
/// answer came back. A client that followed the redirect would have
/// connected before it answered at all.
const WATCH: Duration = Duration::from_millis(300);

/// A listener that answers every request with `answer` and counts the
/// connections it accepted.
async fn listener(answer: String) -> (String, Arc<AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let accepted = Arc::new(AtomicUsize::new(0));
    let counted = Arc::clone(&accepted);
    tokio::spawn(async move {
        loop {
            let (mut socket, _) = listener.accept().await.unwrap();
            counted.fetch_add(1, Ordering::SeqCst);
            let answer = answer.clone();
            tokio::spawn(async move {
                read_head(&mut socket).await;
                socket.write_all(answer.as_bytes()).await.unwrap();
            });
        }
    });
    (address, accepted)
}

/// Reads up to the end of a request's head; the body, if any, is left
/// unread, which no answer here depends on.
async fn read_head(socket: &mut TcpStream) {
    let mut read = Vec::new();
    let mut buffer = [0u8; 4096];
    while !read.windows(4).any(|window| window == b"\r\n\r\n") {
        let count = socket.read(&mut buffer).await.unwrap();
        if count == 0 {
            return;
        }
        read.extend_from_slice(&buffer[..count]);
    }
}

fn answer(status_line: &str, extra_header: &str) -> String {
    format!(
        "HTTP/1.1 {status_line}\r\n{extra_header}\
         Content-Length: 0\r\nConnection: close\r\n\r\n"
    )
}

fn enrolment_post(url: String) -> Request {
    Request {
        method: Method::Post,
        url,
        headers: vec![(
            "Content-Type".to_owned(),
            "application/json".to_owned(),
        )],
        body: br#"{"api_key":"the key"}"#.to_vec(),
        carries: Carries::Nothing,
    }
}

async fn send(request: Request) -> keepclone_sync::Response {
    let http = NativeHttp::new();
    tokio::time::timeout(GIVE_UP, http.send(request))
        .await
        .unwrap_or_else(|_| panic!("still waiting after {GIVE_UP:?}"))
        .unwrap()
}

#[tokio::test]
async fn a_307_comes_back_as_the_answer_and_its_target_is_never_reached() {
    let (elsewhere, reached) = listener(answer("200 OK", "")).await;
    let moved = format!("Location: {elsewhere}/auth/enrol\r\n");
    let (server, _) = listener(answer("307 Temporary Redirect", &moved)).await;

    let answered = send(enrolment_post(format!("{server}/auth/enrol"))).await;
    tokio::time::sleep(WATCH).await;

    assert_eq!(answered.status, 307);
    assert_eq!(reached.load(Ordering::SeqCst), 0);
    // The target was listening all along: the silence is the client's.
    let direct = send(enrolment_post(format!("{elsewhere}/auth/enrol"))).await;
    assert_eq!(direct.status, 200);
    assert_eq!(reached.load(Ordering::SeqCst), 1);
}
