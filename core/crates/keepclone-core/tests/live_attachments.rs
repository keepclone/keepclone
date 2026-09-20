//! A note's pictures against a real server: the three statuses only the
//! backend can settle.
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

use keepclone_core::{
    Account, AccountError, Image, ImageUnreadable, PassOutcome, PictureSize,
};
use keepclone_sync::NativeHttp;
use live_support::LiveAccount;

/// The platform's measurement, in memory. A live test is about the wire
/// and not about any shell's decoder, so it answers one size.
struct FixedSize;

impl Image for FixedSize {
    async fn measure(
        &self,
        _bytes: &[u8],
    ) -> Result<PictureSize, ImageUnreadable> {
        Ok(PictureSize {
            width: 640,
            height: 480,
        })
    }
}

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
        .attach_picture(&note_id, &picture, &FixedSize)
        .await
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
        .attach_picture(&note_id, &picture, &FixedSize)
        .await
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
        .attach_picture(&note_id, &picture, &FixedSize)
        .await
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
