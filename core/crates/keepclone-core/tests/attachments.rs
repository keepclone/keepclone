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
    Account, AccountError, AttachmentRef, ENVELOPE_OVERHEAD_BYTES, Enrolment,
    KEYRING_ENTRY, MAX_PIXELS, ServerConfig, Storage, SystemClock,
};
use std::collections::BTreeSet;

use keepclone_crypto::blob_envelope::is_address;
use keepclone_crypto::keyring::Keyring;
use keepclone_document::{Document, FieldWrite, LoroDocument, Rank};
use keepclone_storage::rusqlite::{Connection, params};
use keepclone_sync::wire::DEFAULT_MAX_BLOB_BYTES;
use keepclone_sync::{Method, RecordType};
use support::{FakeSecureStore, block_on, temporary_database};

/// What a shell's picker hands over: the bytes, and the size its
/// platform decoder measured. The declared type is what a picker would
/// say about a PNG.
fn attach(
    account: &mut Account<FakeServer, SystemClock>,
    note_id: &str,
    bytes: &[u8],
    width: u32,
    height: u32,
) -> Result<AttachmentRef, AccountError> {
    account.attach_picture(note_id, bytes, width, height, "image/png")
}

fn server_config() -> ServerConfig {
    ServerConfig {
        base_url: "http://127.0.0.1:1".to_owned(),
        token: "token".into(),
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

    let entry = attach(&mut account, &note_id, &bytes, 640, 480).unwrap();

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

    let entry = attach(&mut account, &note_id, &png(b"x"), 12, 34).unwrap();

    let note = account.note(&note_id).unwrap();
    assert_eq!(note.attachments, vec![entry]);
}

#[test]
fn the_same_bytes_attached_twice_are_two_addresses() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let bytes = png(b"one picture, twice");

    let first = attach(&mut account, &note_id, &bytes, 8, 8).unwrap();
    let second = attach(&mut account, &note_id, &bytes, 8, 8).unwrap();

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

    attach(&mut account, &note_id, &png(b"p"), 4, 4).unwrap();

    assert!(!account.note(&note_id).unwrap().is_empty());
}

/// The largest picture that seals to a blob of `max_blob_bytes`: the
/// server counts the sealed blob, the refusal counts the picture.
fn largest_picture(max_blob_bytes: usize) -> usize {
    max_blob_bytes - ENVELOPE_OVERHEAD_BYTES
}

fn default_max_blob_bytes() -> usize {
    usize::try_from(DEFAULT_MAX_BLOB_BYTES).unwrap()
}

/// Whether the refusal is the byte cap's, at `limit`.
fn refused_at(refused: &AccountError, limit: usize) -> bool {
    matches!(
        refused,
        AccountError::AttachmentTooLarge { limit_bytes, .. }
            if *limit_bytes == limit
    )
}

#[test]
fn before_the_server_has_said_a_cap_a_picture_is_held_to_the_default() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let limit = largest_picture(default_max_blob_bytes());
    let bytes = png(&vec![0; limit]);

    let refused = attach(&mut account, &note_id, &bytes, 2, 2).unwrap_err();

    assert!(refused_at(&refused, limit), "{refused:?}");
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
}

/// The server's cap is below the default, and the picture sits between
/// the two: without the read it would be sealed, sent and refused 413
/// for good.
#[test]
fn a_picture_over_the_servers_cap_is_refused_on_the_device_before_sealing() {
    let server = FakeServer::new();
    server.set_max_blob_bytes(4096);
    let mut account = account_over(&server);
    let note_id = account.create_note().unwrap();
    block_on(account.transfer_pass()).unwrap();
    server.clear_requests();

    let bytes = png(&[0; 5000]);
    let refused = attach(&mut account, &note_id, &bytes, 2, 2).unwrap_err();

    assert!(refused_at(&refused, largest_picture(4096)), "{refused:?}");
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
    let undelivered = account.undelivered_attachments().unwrap();
    assert!(undelivered.owed.is_empty(), "no blob row: {undelivered:?}");
    block_on(account.transfer_pass()).unwrap();
    assert!(server.blob_requests().is_empty(), "no upload went out");
}

#[test]
fn a_picture_under_the_servers_cap_is_attached() {
    let server = FakeServer::new();
    server.set_max_blob_bytes(4096);
    let mut account = account_over(&server);
    let note_id = account.create_note().unwrap();
    block_on(account.transfer_pass()).unwrap();

    let attached = attach(&mut account, &note_id, &png(&[0; 1000]), 2, 2);

    assert!(attached.is_ok(), "{attached:?}");
}

/// As a server naming no version is read as version 1 (ADR-0029).
#[test]
fn a_server_that_names_no_cap_is_read_as_the_default() {
    let server = FakeServer::new();
    server.set_max_blob_bytes(4096);
    server.stop_publishing_max_blob_bytes();
    let mut account = account_over(&server);
    let note_id = account.create_note().unwrap();
    block_on(account.transfer_pass()).unwrap();

    let attached = attach(&mut account, &note_id, &png(&[0; 5000]), 2, 2);

    assert!(attached.is_ok(), "{attached:?}");
}

/// Kept in the account's database, so an account opened offline still
/// refuses against the last number the server said.
#[test]
fn the_servers_cap_holds_after_a_reopen_with_no_server_answering() {
    let server = FakeServer::new();
    server.set_max_blob_bytes(4096);
    let database = temporary_database();
    let keyring = keyring_json();
    let mut first = account_on_file_over(database.path(), &server, &keyring);
    block_on(first.transfer_pass()).unwrap();
    drop(first.close());
    server.set_unreachable(true);

    let mut reopened = account_on_file_over(database.path(), &server, &keyring);
    let note_id = reopened.create_note().unwrap();
    let refused =
        attach(&mut reopened, &note_id, &png(&[0; 5000]), 2, 2).unwrap_err();

    assert!(refused_at(&refused, largest_picture(4096)), "{refused:?}");
}

/// Sealed under one number, refused 413 after the server lowered it: the
/// mark is for good, and the next pass sends nothing.
#[test]
fn a_picture_the_server_refused_after_lowering_its_cap_stays_too_large() {
    let server = FakeServer::new();
    let mut account = account_over(&server);
    let note_id = account.create_note().unwrap();
    block_on(account.transfer_pass()).unwrap();
    let entry = attach(&mut account, &note_id, &png(&[0; 5000]), 2, 2).unwrap();
    server.set_max_blob_bytes(4096);

    block_on(account.transfer_pass()).unwrap();
    block_on(account.transfer_pass()).unwrap();

    let undelivered = account.undelivered_attachments().unwrap();
    assert!(
        undelivered.too_large.contains(&entry.hash),
        "{undelivered:?}"
    );
    assert!(undelivered.owed.is_empty(), "{undelivered:?}");
    let puts = server
        .blob_requests()
        .into_iter()
        .filter(|(method, _)| *method == Method::Put)
        .count();
    assert_eq!(puts, 1, "refused once, and not sent again");
}

#[test]
fn a_picture_over_the_pixel_cap_is_refused_and_nothing_is_written() {
    let mut account = account();
    let note_id = account.create_note().unwrap();

    let refused =
        attach(&mut account, &note_id, &png(b"p"), 40_000, 40_000).unwrap_err();

    assert!(matches!(
        refused,
        AccountError::PictureTooManyPixels { limit_pixels, .. }
            if limit_pixels == MAX_PIXELS
    ));
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
    assert_eq!(account.attachments_not_on_device().unwrap(), 0);
}

#[test]
fn bytes_that_are_not_a_picture_are_refused_and_the_reason_says_so() {
    let mut account = account();
    let note_id = account.create_note().unwrap();

    let refused =
        attach(&mut account, &note_id, b"not a picture", 4, 4).unwrap_err();

    // The declared type is not trusted, but it is quoted back: a bug
    // report needs to say what the shell believed it handed over.
    assert!(matches!(
        refused,
        AccountError::PictureUnreadable { ref reason }
            if reason.contains("image/png")
    ));
    assert!(account.note(&note_id).unwrap().attachments.is_empty());
}

/// Veto #10: the declared type is not believed and not written, and
/// disagreeing with it is not a refusal — a shell's cosmetic
/// `image/jpg` must not block a picture every device can draw.
#[test]
fn the_entry_carries_the_sniffed_type_and_not_the_declared_one() {
    let mut account = account();
    let note_id = account.create_note().unwrap();

    let entry = account
        .attach_picture(&note_id, &png(b"p"), 4, 4, "image/jpg")
        .unwrap();

    assert_eq!(entry.mime, "image/png");
}

#[test]
fn a_picture_with_no_area_to_lay_out_is_refused() {
    let mut account = account();
    let note_id = account.create_note().unwrap();

    let refused =
        attach(&mut account, &note_id, &png(b"p"), 0, 800).unwrap_err();

    assert!(matches!(refused, AccountError::PictureUnreadable { .. }));
}

#[test]
fn attaching_to_a_note_no_session_holds_open_is_refused() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    account.close_note(&note_id).unwrap();

    let refused = attach(&mut account, &note_id, &png(b"p"), 4, 4).unwrap_err();

    assert!(matches!(refused, AccountError::NoteNotOpen));
}

#[test]
fn removing_the_entry_takes_the_picture_off_the_note() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let entry = attach(&mut account, &note_id, &png(b"p"), 4, 4).unwrap();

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

    attach(&mut account, &note_id, &png(b"p"), 4, 4).unwrap();

    assert_eq!(account.attachments_not_on_device().unwrap(), 0);
}

#[test]
fn deleting_a_note_leaves_no_picture_of_it_named_on_this_device() {
    let mut account = account();
    let note_id = account.create_note().unwrap();
    let entry = attach(&mut account, &note_id, &png(b"p"), 4, 4).unwrap();
    account.close_note(&note_id).unwrap();

    account.delete_record(&note_id).unwrap();

    assert_eq!(account.attachments_not_on_device().unwrap(), 0);
    assert!(account.notes().unwrap().is_empty());
    // The bytes are still the only copy there is until the server has
    // taken the delete, so the picture is still openable here.
    assert!(block_on(account.attachment_bytes(&entry.hash)).is_ok());
}

fn keyring_json() -> String {
    let keyring = Keyring::generate().unwrap();
    String::from_utf8(keyring.encode().unwrap()).unwrap()
}

/// An account over `location` and `server`, under one keyring, so a
/// test can close it and open the same one again.
fn account_on_file_over(
    location: &str,
    server: &FakeServer,
    keyring_json: &str,
) -> Account<FakeServer, SystemClock> {
    Account::open_with(
        Storage::open(location).unwrap(),
        keyring_json,
        server_config(),
        server.clone(),
        SystemClock,
    )
    .unwrap()
}

/// An account over a database file, so a second connection can reach
/// the rows under it.
fn account_on_file(location: &str) -> Account<FakeServer, SystemClock> {
    let keyring = Keyring::generate().unwrap();
    let json = String::from_utf8(keyring.encode().unwrap()).unwrap();
    Account::open_with(
        Storage::open(location).unwrap(),
        &json,
        server_config(),
        FakeServer::new(),
        SystemClock,
    )
    .unwrap()
}

/// Overwrites the note's stored document with bytes no decode reads,
/// from beside the account, as a fault in the row would be.
fn break_stored_note(location: &str, note_id: &str) {
    Connection::open(location)
        .unwrap()
        .execute(
            "UPDATE sync_records SET document = x'00ff' WHERE record_id = ?1",
            [note_id],
        )
        .unwrap();
}

/// The status asks for the notes with a picture owed after every writing
/// command, so with nothing owed the answer comes from the blob table
/// alone. Pinned with a note no decode could read: a walk would fail on
/// it, and an answer that reads no note does not.
#[test]
fn with_no_picture_owed_the_owed_notes_are_answered_reading_no_note() {
    let database = temporary_database();
    let location = database.path();
    let mut account = account_on_file(location);
    let note_id = account.create_note().unwrap();
    account.close_note(&note_id).unwrap();
    break_stored_note(location, &note_id);

    let owed = account.notes_with_owed_attachments();

    assert_eq!(owed.unwrap(), Vec::<String>::new());
}

/// The open note's row grows with every keystroke, and the list is asked
/// for after each one, so the open note is read from its session. Pinned
/// with a row no decode could read under a session that is fine.
#[test]
fn an_open_notes_owed_picture_is_listed_from_its_session_not_its_row() {
    let database = temporary_database();
    let location = database.path();
    let mut account = account_on_file(location);
    let note_id = account.create_note().unwrap();
    attach(&mut account, &note_id, &png(b"an owed picture"), 10, 10).unwrap();
    break_stored_note(location, &note_id);

    let owed = account.notes_with_owed_attachments();

    assert_eq!(owed.unwrap(), vec![note_id]);
}

// ---- the status's three answers against a walk of every note -------------

/// An address nobody on this device holds bytes for.
fn an_address(fill: char) -> String {
    fill.to_string().repeat(64)
}

/// A note's stored bytes naming `hashes`, written by another device: what
/// no command here can make, since a picture reaches a note only with its
/// bytes.
fn a_note_naming(hashes: &[&str], trashed: bool) -> Vec<u8> {
    let mut note =
        LoroDocument::new(9, 1_700_000_000, Rank::between(None, None).unwrap())
            .unwrap();
    note.insert_title(0, "named").unwrap();
    for hash in hashes {
        let entry = keepclone_document::AttachmentRef {
            hash: (*hash).to_owned(),
            mime: "image/png".to_owned(),
            width: Some(4),
            height: Some(3),
        };
        note.add_attachment(&entry).unwrap();
    }
    if trashed {
        let stamp = FieldWrite::TrashedAt(Some(1_700_000_000));
        note.write_field(stamp).unwrap();
    }
    note.commit();
    note.export_local().unwrap()
}

/// A row written from beside the account, as a pull would leave it.
fn store_row(location: &str, note_id: &str, document: &[u8], tombstoned: bool) {
    Connection::open(location)
        .unwrap()
        .execute(
            "INSERT INTO sync_records (record_id, type, document, tombstoned) \
             VALUES (?1, ?2, ?3, ?4)",
            params![
                note_id,
                RecordType::Note.wire_name(),
                document,
                tombstoned
            ],
        )
        .unwrap();
}

/// Runs `sql` beside the account.
fn beside(location: &str, sql: &str) {
    Connection::open(location)
        .unwrap()
        .execute_batch(sql)
        .unwrap();
}

/// The three answers as a walk of every note reads them, with the rules
/// each list keeps (B107, F135): every note naming an owed picture,
/// trashed ones included; every live note naming a refused one, with how
/// many; and every well-formed address a note names that this device
/// holds no bytes for and the account has not answered deleted, each
/// once, with every note naming one of them.
fn walked_answers(
    account: &mut Account<FakeServer, SystemClock>,
    location: &str,
) -> (Vec<String>, Vec<(String, usize)>, Missing) {
    let undelivered = account.undelivered_attachments().unwrap();
    let notes = account.notes().unwrap();
    let held = addresses_beside(location, "SELECT address FROM blob_contents");
    let deleted = addresses_beside(
        location,
        "SELECT address FROM blobs WHERE state = 'deleted_on_account'",
    );
    let hashes = |note: &keepclone_document::Note| -> Vec<String> {
        note.attachments
            .iter()
            .map(|entry| entry.hash.clone())
            .collect()
    };
    let owed = notes
        .iter()
        .filter(|listing| {
            hashes(&listing.note)
                .iter()
                .any(|hash| undelivered.owed.contains(hash))
        })
        .map(|listing| listing.id.clone())
        .collect();
    let refused = notes
        .iter()
        .filter(|listing| listing.note.trashed_at.is_none())
        .map(|listing| {
            let count = hashes(&listing.note)
                .iter()
                .filter(|hash| undelivered.too_large.contains(*hash))
                .count();
            (listing.id.clone(), count)
        })
        .filter(|(_, count)| *count > 0)
        .collect();
    let can_still_arrive = |hash: &String| {
        is_address(hash) && !held.contains(hash) && !deleted.contains(hash)
    };
    let addresses: BTreeSet<String> = notes
        .iter()
        .flat_map(|listing| hashes(&listing.note))
        .filter(can_still_arrive)
        .collect();
    let naming = notes
        .iter()
        .filter(|listing| hashes(&listing.note).iter().any(can_still_arrive))
        .map(|listing| listing.id.clone())
        .collect();
    (owed, refused, (addresses, naming))
}

/// The pictures not on this device, by address, and the notes naming
/// one of them.
type Missing = (BTreeSet<String>, BTreeSet<String>);

/// The addresses `sql` selects, read beside the account.
fn addresses_beside(location: &str, sql: &str) -> BTreeSet<String> {
    let db = Connection::open(location).unwrap();
    let mut statement = db.prepare(sql).unwrap();
    statement
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

/// **The owed list, the refused list, and the pictures not on this
/// device with the notes naming them, answer what a walk of every note
/// answers**, on an account holding each kind of note a query over the
/// index has to get right: one with an entry, one written since the last
/// read and so without, the open one, a trashed one, a deleted one, a
/// tombstoned row whose entry was left behind, two notes naming one
/// address, an address that is not well formed, and on each path an
/// address the account answered deleted that this device holds no bytes
/// for, which no answer counts — and a note naming only such an address,
/// which no answer lists. The entry of the note written since is taken
/// away before each answer, so each one has to read it apart.
#[test]
fn the_status_answers_what_a_walk_of_every_note_answers() {
    let database = temporary_database();
    let location = database.path();
    let mut account = account_on_file(location);
    let indexed = account.create_note().unwrap();
    let owed = attach(&mut account, &indexed, &png(b"owed"), 4, 4).unwrap();
    let refused = attach(&mut account, &indexed, &png(b"refused"), 4, 4)
        .unwrap()
        .hash;
    let confirmed = attach(&mut account, &indexed, &png(b"stored"), 4, 4)
        .unwrap()
        .hash;
    account.close_note(&indexed).unwrap();
    let owed = owed.hash;
    beside(
        location,
        &format!(
            "UPDATE blobs SET too_large = 1 WHERE address = '{refused}'; \
             UPDATE blobs SET state = 'confirmed' \
                 WHERE address = '{confirmed}'"
        ),
    );
    let (named_twice, kept_by_a_tombstone, open_only) =
        (an_address('a'), an_address('b'), an_address('c'));
    // One address the account answered deleted on each path the count
    // reads: the index, the note it misses, and the open note.
    let (deleted_indexed, deleted_since, deleted_open) =
        (an_address('e'), an_address('f'), an_address('9'));
    beside(
        location,
        &format!(
            "INSERT INTO blobs (address, state, size_bytes, sealed_at) \
             VALUES ('{deleted_indexed}', 'deleted_on_account', 0, 0), \
                 ('{deleted_since}', 'deleted_on_account', 0, 0), \
                 ('{deleted_open}', 'deleted_on_account', 0, 0)"
        ),
    );
    let trashed = "a1111111-0000-4000-8000-000000000001";
    let deleted = "a1111111-0000-4000-8000-000000000002";
    let misshapen = "a1111111-0000-4000-8000-000000000003";
    store_row(
        location,
        trashed,
        &a_note_naming(&[&refused, &owed], true),
        false,
    );
    store_row(
        location,
        deleted,
        &a_note_naming(&[&open_only], false),
        false,
    );
    let named = a_note_naming(
        &["../not-an-address", &named_twice, &deleted_indexed],
        false,
    );
    store_row(location, misshapen, &named, false);
    // A note whose only missing picture can never arrive: listed nowhere.
    let only_deleted = "a1111111-0000-4000-8000-000000000007";
    let naming_deleted = a_note_naming(&[&deleted_indexed], false);
    store_row(location, only_deleted, &naming_deleted, false);
    account.notes().unwrap();
    beside(
        location,
        &format!("DELETE FROM sync_records WHERE record_id = '{deleted}'"),
    );
    let tombstone = "a1111111-0000-4000-8000-000000000004";
    let left_behind = a_note_naming(&[&refused, &kept_by_a_tombstone], false);
    store_row(location, tombstone, &left_behind, true);
    beside(
        location,
        &format!(
            "INSERT INTO note_index (record_id, note) VALUES ('{tombstone}', \
                 '{{}}'); \
             INSERT INTO note_index_addresses (record_id, position, address) \
                 VALUES ('{tombstone}', 0, '{refused}'), \
                 ('{tombstone}', 1, '{kept_by_a_tombstone}')"
        ),
    );
    let unindexed = "a1111111-0000-4000-8000-000000000005";
    let only_since = an_address('d');
    let since = a_note_naming(
        &[&owed, &named_twice, &only_since, &deleted_since],
        false,
    );
    store_row(location, unindexed, &since, false);
    let open = "a1111111-0000-4000-8000-000000000006";
    store_row(
        location,
        open,
        &a_note_naming(&[&owed, &open_only, &deleted_open], false),
        false,
    );
    account.open_note(open).unwrap();
    let unindex = format!(
        "DELETE FROM note_index WHERE record_id = '{unindexed}'; \
         DELETE FROM note_index_addresses WHERE record_id = '{unindexed}'"
    );

    beside(location, &unindex);
    let owed_notes = account.notes_with_owed_attachments().unwrap();
    beside(location, &unindex);
    let refused_notes = account.notes_with_refused_attachments().unwrap();
    beside(location, &unindex);
    let missing = account.attachments_not_on_device().unwrap();
    beside(location, &unindex);
    let listed = account.missing_attachments().unwrap();

    let (walked_owed, walked_refused, (walked_missing, walked_naming)) =
        walked_answers(&mut account, location);
    assert_eq!(owed_notes, walked_owed);
    let refused_notes: Vec<(String, usize)> = refused_notes
        .into_iter()
        .map(|note| (note.note_id, note.count))
        .collect();
    assert_eq!(refused_notes, walked_refused);
    assert_eq!(missing, walked_missing.len());
    assert_eq!(listed.addresses, walked_missing);
    assert_eq!(listed.notes, walked_naming);
    assert_eq!(walked_owed.len(), 4, "{walked_owed:?}");
    assert_eq!(walked_refused, vec![(indexed.clone(), 1)]);
    assert_eq!(walked_missing.len(), 3);
    let naming: BTreeSet<String> =
        [misshapen, unindexed, open].map(str::to_owned).into();
    assert_eq!(walked_naming, naming, "the reference itself");
}

/// The sign-out drops every table and builds the schema again, so the
/// blob tables are covered by construction rather than by a list somebody
/// has to remember to extend. This is what proves it for the bytes.
#[test]
fn a_signed_out_device_holds_no_blob_bytes() {
    let server = FakeServer::new();
    let secrets = FakeSecureStore::new();
    let database = temporary_database();
    let location = database.path();
    let enrolment = || {
        Enrolment::new(
            Storage::open(location).unwrap(),
            server.clone(),
            secrets.clone(),
        )
        .unwrap()
    };
    let key = server.mint_api_key();
    block_on(enrolment().enrol("https://notes.test", &key, None, false))
        .unwrap();
    let keyring_json = secrets.peek(KEYRING_ENTRY).unwrap();
    let mut account = Account::open_with(
        Storage::open(location).unwrap(),
        &keyring_json,
        server_config(),
        server.clone(),
        SystemClock,
    )
    .unwrap();
    let note_id = account.create_note().unwrap();
    let entry = attach(&mut account, &note_id, &png(b"p"), 4, 4).unwrap();
    account.close().close().unwrap();

    block_on(enrolment().sign_out()).unwrap();

    let mut reopened = Account::open_with(
        Storage::open(location).unwrap(),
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
