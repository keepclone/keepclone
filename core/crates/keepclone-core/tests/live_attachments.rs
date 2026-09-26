//! A note's pictures against a real server: the three statuses only the
//! backend can settle, and a picture's way up and down through the
//! session's parked transfer as well as the account's.
//!
//! Every test is `#[ignore]`d, because each needs a backend: bring up a
//! stack of your own as `backend/README.md` says, never the shared one,
//! and run
//!
//! ```text
//! cd core && KEEPCLONE_SERVER_URL=http://localhost:8101 \
//!     cargo test -p keepclone-core --test live_attachments -- --ignored
//! ```
//!
//! A test fails, rather than passing vacuously, when the variable is
//! unset or the server does not answer. Each test creates an account of
//! its own and a keyring generated here; no key material reaches the
//! server, and nothing asserted here would need the server to have read
//! a byte of a blob (ADR-0001).
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod live_support;

use keepclone_core::account_api::PassOutcome;
use keepclone_core::application::{
    Command, CoreEvent, Operation, PassEnded, PassOutcome as Outcome, Reply,
};
use keepclone_core::{Account, AccountError, Session};
use keepclone_sync::NativeHttp;
use live_support::{FakeSecureStore, LiveAccount, LiveDevice};
use tokio::task::LocalSet;

/// The size a shell would have measured. A live test is about the wire
/// and not about any platform's decoder, so every picture is this one.
const WIDTH: u32 = 640;
const HEIGHT: u32 = 480;

/// A PNG's leading bytes and a body that makes each call's picture its
/// own: two tests sharing an address would share the account's row.
fn png(body: &str) -> Vec<u8> {
    let mut bytes = vec![0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    bytes.extend_from_slice(body.as_bytes());
    bytes
}

async fn pass(account: &mut Account<NativeHttp>) {
    assert_eq!(account.sync_pass().await.unwrap(), PassOutcome::Completed);
}

async fn transfer(account: &mut Account<NativeHttp>) {
    let outcome = account.transfer_pass().await.unwrap();
    assert_eq!(outcome.ended, PassOutcome::Completed);
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_picture_attached_on_one_device_opens_on_a_second() {
    let live = LiveAccount::create().await;
    let laptop = live.enrol("attach-laptop").await;
    let phone = live.enrol("attach-phone").await;
    let picture = png("a picture two devices share");

    let mut first = laptop.open();
    first.bootstrap().await.unwrap();
    let note_id = first.create_note().unwrap();
    let entry = first
        .attach_picture(&note_id, &picture, WIDTH, HEIGHT, "image/png")
        .unwrap();
    first.close_record(&note_id).unwrap();
    pass(&mut first).await;
    transfer(&mut first).await;

    let mut second = phone.open();
    second.bootstrap().await.unwrap();
    transfer(&mut second).await;

    assert_eq!(second.attachments_not_on_device().unwrap(), 0);
    let opened = second.attachment_bytes(&entry.hash).await.unwrap();
    assert_eq!(opened, picture);
    let note = second.note(&note_id).unwrap();
    assert_eq!(note.attachments, vec![entry]);
}

/// A device's session as a shell holds it, opened on the account the
/// device enrolled on.
async fn opened_session(device: &LiveDevice) -> Session<FakeSecureStore> {
    let mut session =
        Session::new(device.storage(), device.secrets().clone()).unwrap();
    let (started, _) = session.dispatch(1, Command::Start).await;
    assert_eq!(started, Reply::Started);
    let open = Command::Open {
        app_version: "1.0.0".to_owned(),
    };
    let (opened, _) = session.dispatch(2, open).await;
    assert!(matches!(opened, Reply::Opened { .. }), "{opened:?}");
    session
}

async fn dispatched(
    session: &mut Session<FakeSecureStore>,
    command: Command,
) -> Reply {
    session.dispatch(9, command).await.0
}

/// A record pass through the session's parked path, each call sent and
/// its answer handed back until it is over; panics unless it completed.
async fn synced(session: &mut Session<FakeSecureStore>) {
    let (accepted, mut events) = session.dispatch(4, Command::SyncPass).await;
    assert_eq!(accepted, Reply::Accepted);
    while let Some(call) = session.take_call() {
        events.extend(session.arrived(call.await).await);
    }
    let completed = CoreEvent::PassFinished {
        command_id: 4,
        ended: PassEnded::Record {
            outcome: Outcome::Completed,
        },
    };
    assert!(events.contains(&completed), "{events:?}");
}

/// A note of the session's own, open, holding `picture`.
async fn an_open_note_holding(
    session: &mut Session<FakeSecureStore>,
    picture: Vec<u8>,
) -> String {
    let Reply::NoteCreated { note_id } =
        dispatched(session, Command::CreateNote).await
    else {
        panic!("the note was not created");
    };
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(dispatched(session, open).await, Reply::Done);
    let attach = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::AttachPicture {
            bytes: picture,
            width: WIDTH,
            height: HEIGHT,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let attached = dispatched(session, attach).await;
    assert!(matches!(attached, Reply::Edited { .. }), "{attached:?}");
    note_id
}

/// A transfer pass through the session's parked path, the way the
/// phone's loop drives it; while its first call is out — sent, its
/// answer not yet taken — a keystroke goes into `typing` and has to be
/// answered. Answers how the pass ended.
async fn a_parked_transfer_typing_into(
    session: &mut Session<FakeSecureStore>,
    typing: &str,
) -> PassEnded {
    let (accepted, mut events) =
        session.dispatch(3, Command::TransferPass).await;
    assert_eq!(accepted, Reply::Accepted);
    let mut first = true;
    while let Some(call) = session.take_call() {
        let answer = tokio::task::spawn_local(call);
        if first {
            let Reply::NoteRead { note } = dispatched(
                session,
                Command::Note {
                    note_id: typing.to_owned(),
                },
            )
            .await
            else {
                panic!("the note was not read");
            };
            let typed = Command::Edit {
                note_id: typing.to_owned(),
                operation: Operation::InsertText {
                    at: 0,
                    text: "typed while it went ".to_owned(),
                },
                view: note.view,
            };
            let edited = dispatched(session, typed).await;
            assert!(matches!(edited, Reply::Edited { .. }), "{edited:?}");
            first = false;
        }
        events.extend(session.arrived(answer.await.unwrap()).await);
    }
    events
        .into_iter()
        .find_map(|event| match event {
            CoreEvent::PassFinished {
                command_id: 3,
                ended,
            } => Some(ended),
            _ => None,
        })
        .expect("the pass ended")
}

/// The picture goes up from one session and comes down on another, each
/// through the parked path, a keystroke answered while each call was
/// out. The calls are spawned on a `LocalSet`, as the phone's loop
/// spawns them, so each is on the wire while the keystroke is served.
#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_picture_goes_up_and_comes_down_through_the_parked_path() {
    LocalSet::new()
        .run_until(a_picture_travels_through_two_sessions())
        .await;
}

async fn a_picture_travels_through_two_sessions() {
    let live = LiveAccount::create().await;
    let laptop = live.enrol("parked-laptop").await;
    let phone = live.enrol("parked-phone").await;
    let picture = png("a picture that travels while notes are typed");

    let mut first = opened_session(&laptop).await;
    let note_id = an_open_note_holding(&mut first, picture.clone()).await;
    let went_up = a_parked_transfer_typing_into(&mut first, &note_id).await;
    synced(&mut first).await;

    let mut second = opened_session(&phone).await;
    let Reply::NoteCreated { note_id: own } =
        dispatched(&mut second, Command::CreateNote).await
    else {
        panic!("the note was not created");
    };
    let open = Command::OpenNote {
        note_id: own.clone(),
    };
    assert_eq!(dispatched(&mut second, open).await, Reply::Done);
    let came_down = a_parked_transfer_typing_into(&mut second, &own).await;

    let uploaded = |ended: &PassEnded| match ended {
        PassEnded::Transfer { transfer } => {
            (transfer.uploaded, transfer.downloaded, transfer.outcome)
        }
        other => panic!("the transfer did not run to its end: {other:?}"),
    };
    assert_eq!(uploaded(&went_up), (1, 0, Outcome::Completed));
    assert_eq!(uploaded(&came_down), (0, 1, Outcome::Completed));
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(dispatched(&mut second, open).await, Reply::Done);
    let read = Command::Note { note_id };
    let Reply::NoteRead { note } = dispatched(&mut second, read).await else {
        panic!("the note did not reach the phone");
    };
    let hash = note.attachments[0].hash.clone();
    let bytes =
        dispatched(&mut second, Command::AttachmentBytes { hash }).await;
    assert_eq!(bytes, Reply::Bytes { bytes: picture });
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn removing_a_picture_deletes_it_on_the_account() {
    let live = LiveAccount::create().await;
    let laptop = live.enrol("remove-laptop").await;
    let phone = live.enrol("remove-phone").await;
    let picture = png("a picture one device removes");

    let mut first = laptop.open();
    first.bootstrap().await.unwrap();
    let note_id = first.create_note().unwrap();
    let entry = first
        .attach_picture(&note_id, &picture, WIDTH, HEIGHT, "image/png")
        .unwrap();
    first.close_record(&note_id).unwrap();
    pass(&mut first).await;
    transfer(&mut first).await;

    first.remove_attachment(&note_id, &entry.hash).unwrap();
    first.close_record(&note_id).unwrap();
    // The delete goes out first in the pass, before the pull and the
    // push (ADR-0014 §5).
    pass(&mut first).await;

    // A device that never had the bytes is told the picture is gone,
    // rather than asked to wait for bytes that will never arrive.
    let mut second = phone.open();
    second.bootstrap().await.unwrap();
    let asked = second.attachment_bytes(&entry.hash).await;
    assert!(
        matches!(asked, Err(AccountError::BlobDeleted { .. })),
        "{asked:?}"
    );
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn an_upload_to_a_deleted_address_is_answered_deleted() {
    let live = LiveAccount::create().await;
    let laptop = live.enrol("deleted-laptop").await;
    let phone = live.enrol("deleted-phone").await;
    let picture = png("a picture removed while an upload was out");

    // The laptop removes the picture, so the account keeps a marker.
    let mut first = laptop.open();
    first.bootstrap().await.unwrap();
    let note_id = first.create_note().unwrap();
    let entry = first
        .attach_picture(&note_id, &picture, WIDTH, HEIGHT, "image/png")
        .unwrap();
    first.close_record(&note_id).unwrap();
    pass(&mut first).await;
    transfer(&mut first).await;
    first.remove_attachment(&note_id, &entry.hash).unwrap();
    first.close_record(&note_id).unwrap();
    pass(&mut first).await;

    // The phone sealed the same plaintext under the same content key it
    // cannot have, so it uploads to the address the note still names on
    // its own copy of the log.
    let mut second = phone.open();
    second.bootstrap().await.unwrap();
    let held = second.note(&note_id).unwrap();
    assert!(held.attachments.is_empty(), "the removal reached the phone");

    // Asking for the address the account has a marker at says gone, and
    // keeps saying so across a restart.
    let asked = second.attachment_bytes(&entry.hash).await;
    assert!(
        matches!(asked, Err(AccountError::BlobDeleted { .. })),
        "{asked:?}"
    );
    second.close().close().unwrap();
    let mut reopened = phone.open();
    let again = reopened.attachment_bytes(&entry.hash).await;
    assert!(
        matches!(again, Err(AccountError::BlobDeleted { .. })),
        "{again:?}"
    );
}
