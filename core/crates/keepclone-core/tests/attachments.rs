//! A note's pictures through the facade, on one device and without a
//! server: what is refused before anything is sealed, what a note carries
//! afterwards, and what removing a picture or a note leaves behind.
#![allow(clippy::unwrap_used)]

// The engine's fake server, shared rather than copied: the sign-out this
// file proves the blob tables against is the one enrolment drives.
#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use fake_server::FakeServer;
use keepclone_core::{
    Account, AccountError, Enrolment, Image, ImageUnreadable, KEYRING_ENTRY,
    MAX_PIXELS, MAX_PLAINTEXT_BYTES, PictureSize, ServerConfig, Storage,
    SystemClock,
};
use keepclone_crypto::keyring::Keyring;
use support::{FakeSecureStore, block_on, temporary_location};

/// The platform's measurement, in memory: it answers one size for every
/// picture, or refuses.
///
/// Hand-written rather than generated, and it records what it was asked,
/// so a test can say that a refusal never reached the decoder.
struct FakeImage {
    size: PictureSize,
    refusal: Option<String>,
    measured: std::cell::RefCell<Vec<usize>>,
}

impl FakeImage {
    fn sized(width: u32, height: u32) -> Self {
        Self {
            size: PictureSize { width, height },
            refusal: None,
            measured: std::cell::RefCell::new(Vec::new()),
        }
    }

    fn refusing(reason: &str) -> Self {
        Self {
            size: PictureSize {
                width: 1,
                height: 1,
            },
            refusal: Some(reason.to_owned()),
            measured: std::cell::RefCell::new(Vec::new()),
        }
    }

    /// The byte lengths it was asked to measure, in order.
    fn measured(&self) -> Vec<usize> {
        self.measured.borrow().clone()
    }
}

impl Image for FakeImage {
    async fn measure(
        &self,
        bytes: &[u8],
    ) -> Result<PictureSize, ImageUnreadable> {
        self.measured.borrow_mut().push(bytes.len());
        match &self.refusal {
            Some(reason) => Err(ImageUnreadable::new(reason.clone())),
            None => Ok(self.size),
        }
    }
}

fn server_config() -> ServerConfig {
    ServerConfig {
        base_url: "http://127.0.0.1:1".to_owned(),
        token: "token".to_owned(),
        app_version: "test".to_owned(),
    }
}

/// An account over the engine's fake server rather than the network.
///
/// Opening a picture this device does not hold is one download
/// (ADR-0014 §6), so even a test about the device alone needs a server
/// to be told "nothing here yet" by.
fn account() -> Account<FakeServer, SystemClock> {
    account_over(&FakeServer::new())
}

fn account_over(server: &FakeServer) -> Account<FakeServer, SystemClock> {
    let keyring = Keyring::generate().unwrap();
    let json = String::from_utf8(keyring.encode().unwrap()).unwrap();
    Account::open_with(
        Storage::open(":memory:").unwrap(),
        &json,
        server_config(),
        server.clone(),
        SystemClock,
    )
    .unwrap()
}

/// A one-pixel PNG's leading bytes, and enough after them to be a body.
fn png(body: &[u8]) -> Vec<u8> {
    let mut bytes = vec![0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    bytes.extend_from_slice(body);
    bytes
}

#[test]
fn a_picture_attached_comes_back_byte_for_byte() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let bytes = png(b"the first picture");
    let image = FakeImage::sized(640, 480);

    let entry =
        block_on(account.attach_picture(&note_id, &bytes, &image)).unwrap();

    assert_eq!(entry.mime, "image/png");
    assert_eq!(entry.width, Some(640));
    assert_eq!(entry.height, Some(480));
    let opened = block_on(account.attachment_bytes(&entry.hash)).unwrap();
    assert_eq!(opened, bytes);
}

#[test]
fn the_entry_the_picture_left_is_on_the_note() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let image = FakeImage::sized(12, 34);

    let entry =
        block_on(account.attach_picture(&note_id, &png(b"x"), &image)).unwrap();

    let note = account.note(&note_id).unwrap();
    assert_eq!(note.attachments, vec![entry]);
}

#[test]
fn the_same_bytes_attached_twice_are_two_addresses() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let bytes = png(b"one picture, twice");
    let image = FakeImage::sized(8, 8);

    let first =
        block_on(account.attach_picture(&note_id, &bytes, &image)).unwrap();
    let second =
        block_on(account.attach_picture(&note_id, &bytes, &image)).unwrap();

    assert_ne!(first.hash, second.hash);
    assert_eq!(account.note(&note_id).unwrap().attachments.len(), 2);
    assert_eq!(
        block_on(account.attachment_bytes(&second.hash)).unwrap(),
        bytes
    );
}

#[test]
fn a_note_carrying_only_a_picture_is_not_empty() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    assert!(account.note(&note_id).unwrap().is_empty());

    block_on(account.attach_picture(
        &note_id,
        &png(b"p"),
        &FakeImage::sized(4, 4),
    ))
    .unwrap();

    assert!(!account.note(&note_id).unwrap().is_empty());
}

#[test]
fn a_picture_over_the_byte_cap_is_refused_before_it_is_measured() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let image = FakeImage::sized(2, 2);
    let bytes = png(&vec![0; MAX_PLAINTEXT_BYTES]);

    let refused =
        block_on(account.attach_picture(&note_id, &bytes, &image)).unwrap_err();

    assert!(matches!(
        refused,
        AccountError::AttachmentTooLarge { limit_bytes, .. }
            if limit_bytes == MAX_PLAINTEXT_BYTES
    ));
    assert_eq!(image.measured(), Vec::<usize>::new());
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
}

#[test]
fn a_picture_over_the_pixel_cap_is_refused_and_nothing_is_written() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let image = FakeImage::sized(40_000, 40_000);

    let refused =
        block_on(account.attach_picture(&note_id, &png(b"p"), &image))
            .unwrap_err();

    assert!(matches!(
        refused,
        AccountError::PictureTooManyPixels { limit_pixels, .. }
            if limit_pixels == MAX_PIXELS
    ));
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
    assert_eq!(account.attachments_not_on_device().unwrap(), 0);
}

#[test]
fn bytes_that_are_not_a_picture_never_reach_the_measurement() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let image = FakeImage::sized(4, 4);

    let refused =
        block_on(account.attach_picture(&note_id, b"not a picture", &image))
            .unwrap_err();

    assert!(matches!(refused, AccountError::PictureUnreadable { .. }));
    assert_eq!(image.measured(), Vec::<usize>::new());
}

#[test]
fn a_picture_no_shell_can_measure_is_refused_and_nothing_is_sealed() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let image = FakeImage::refusing("no decoder");

    let refused =
        block_on(account.attach_picture(&note_id, &png(b"p"), &image))
            .unwrap_err();

    assert!(matches!(
        refused,
        AccountError::PictureUnreadable { ref reason } if reason == "no decoder"
    ));
    assert_eq!(image.measured(), vec![9]);
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
}

#[test]
fn a_picture_with_no_area_to_lay_out_is_refused() {
    let mut account = account();
    let note_id = account.create_note().unwrap();

    let refused = block_on(account.attach_picture(
        &note_id,
        &png(b"p"),
        &FakeImage::sized(0, 800),
    ))
    .unwrap_err();

    assert!(matches!(refused, AccountError::PictureUnreadable { .. }));
}

#[test]
fn attaching_to_a_note_no_session_holds_open_is_refused() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    account.close_note(&note_id).unwrap();

    let refused = block_on(account.attach_picture(
        &note_id,
        &png(b"p"),
        &FakeImage::sized(4, 4),
    ))
    .unwrap_err();

    assert!(matches!(refused, AccountError::NoteNotOpen));
}

#[test]
fn removing_the_entry_takes_the_picture_off_the_note() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let entry = block_on(account.attach_picture(
        &note_id,
        &png(b"p"),
        &FakeImage::sized(4, 4),
    ))
    .unwrap();

    let edit = account.remove_attachment(&note_id, &entry.hash).unwrap();

    assert!(edit.changed);
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
}

#[test]
fn an_address_this_device_knows_nothing_of_is_not_yet_rather_than_gone() {
    let mut account = account();

    let asked = block_on(account.attachment_bytes(&"a1".repeat(32)));

    assert!(matches!(asked, Err(AccountError::BlobNotYetStored { .. })));
}

#[test]
fn a_picture_a_note_names_and_this_device_holds_is_not_counted_as_missing() {
    let mut account = account();
    let note_id = account.create_note().unwrap();

    block_on(account.attach_picture(
        &note_id,
        &png(b"p"),
        &FakeImage::sized(4, 4),
    ))
    .unwrap();

    assert_eq!(account.attachments_not_on_device().unwrap(), 0);
}

#[test]
fn deleting_a_note_leaves_no_picture_of_it_named_on_this_device() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let entry = block_on(account.attach_picture(
        &note_id,
        &png(b"p"),
        &FakeImage::sized(4, 4),
    ))
    .unwrap();
    account.close_note(&note_id).unwrap();

    account.delete_record(&note_id).unwrap();

    assert_eq!(account.attachments_not_on_device().unwrap(), 0);
    assert!(account.notes().unwrap().is_empty());
    // The bytes are still the only copy there is until the server has
    // taken the delete, so the picture is still openable here.
    assert!(block_on(account.attachment_bytes(&entry.hash)).is_ok());
}

/// The sign-out drops every table and builds the schema again, so the
/// blob tables are covered by construction rather than by a list somebody
/// has to remember to extend. This is what proves it for the bytes.
#[test]
fn a_signed_out_device_holds_no_blob_bytes() {
    let server = FakeServer::new();
    let secrets = FakeSecureStore::new();
    let location = temporary_location();
    let enrolment = || {
        Enrolment::new(
            Storage::open(&location).unwrap(),
            server.clone(),
            secrets.clone(),
        )
        .unwrap()
    };
    let key = server.mint_api_key();
    block_on(enrolment().enrol("https://notes.test", &key, None)).unwrap();
    let keyring_json = secrets.peek(KEYRING_ENTRY).unwrap();
    let mut account = Account::open_with(
        Storage::open(&location).unwrap(),
        &keyring_json,
        server_config(),
        server.clone(),
        SystemClock,
    )
    .unwrap();
    let note_id = account.create_note().unwrap();
    let entry = block_on(account.attach_picture(
        &note_id,
        &png(b"p"),
        &FakeImage::sized(4, 4),
    ))
    .unwrap();
    account.close().close().unwrap();

    block_on(enrolment().sign_out()).unwrap();

    let mut reopened = Account::open_with(
        Storage::open(&location).unwrap(),
        &keyring_json,
        server_config(),
        server.clone(),
        SystemClock,
    )
    .unwrap();
    let asked = block_on(reopened.attachment_bytes(&entry.hash));
    assert!(matches!(asked, Err(AccountError::BlobNotYetStored { .. })));
    assert_eq!(reopened.attachments_not_on_device().unwrap(), 0);
}
