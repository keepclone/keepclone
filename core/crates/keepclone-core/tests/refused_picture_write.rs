//! A picture the store refused to put on an open note, or to take off it,
//! on two devices of one account: what the note shows afterwards, and
//! what every later write of the note stores (`B240`).
//!
//! The fault is a refused insert into one blob table, so the picture's
//! own write fails and every other write of the note still lands: a
//! refused `blobs` row fails the attach before the note is merged, and a
//! refused `blob_deletes` row fails the removal after it.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::{AttachmentRef, NoteOperation};
use keepclone_storage::rusqlite::{Connection, params};
use two_devices::storage_fault::{RowWrite, refuse_writes};
use two_devices::{
    CADENCE, Device, PNG_HEADER, TemporaryDatabase, TwoDevices,
    a_database_file, pass, titled_note,
};

/// One note on two devices, open on `here`, whose database is a file a
/// fault can be put on. The file goes last, after both devices.
struct OpenOnOne {
    devices: TwoDevices,
    here: Device,
    there: Device,
    note_id: String,
    location: String,
    _database: TemporaryDatabase,
}

fn a_note_open_on_one_of_two_devices() -> OpenOnOne {
    let devices = TwoDevices::new();
    let database = a_database_file();
    let location = database.path().to_owned();
    let mut here = devices.device_at(&location);
    let mut there = devices.device();
    let note_id = titled_note(&mut here, "holiday");
    devices.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);
    here.open_note(&note_id).unwrap();
    OpenOnOne {
        devices,
        here,
        there,
        note_id,
        location,
        _database: database,
    }
}

impl OpenOnOne {
    fn attach(
        &mut self,
    ) -> Result<AttachmentRef, keepclone_core::AccountError> {
        self.here
            .attach_picture(&self.note_id, PNG_HEADER, 4, 3, "image/png")
    }

    /// One pass on each device, `here` first: `here`'s pass refreshes
    /// the open note, writing its session when it is ahead of the row,
    /// and seals what it owes; `there` pulls it.
    fn pass_on_both(&mut self) {
        self.devices.clock.advance(CADENCE);
        pass(&mut self.here);
        pass(&mut self.there);
    }

    /// Every later write of the open note a person or a pass makes: a
    /// pass's refresh, an edit, an undo and a redo, another pass, and
    /// the close, which brings the edit due. Both devices pass last.
    fn write_on_and_close(&mut self) {
        self.pass_on_both();
        let typed = NoteOperation::InsertText {
            at: 0,
            text: "sea".to_owned(),
        };
        self.here.edit_note(&self.note_id, typed).unwrap();
        self.here
            .edit_note(&self.note_id, NoteOperation::Undo)
            .unwrap();
        self.here
            .edit_note(&self.note_id, NoteOperation::Redo)
            .unwrap();
        self.pass_on_both();
        self.here.close_note(&self.note_id).unwrap();
        self.pass_on_both();
    }
}

/// Lets every write through again: drops each trigger `refuse_writes`
/// added to the file.
fn stop_refusing(location: &str) {
    let db = Connection::open(location).unwrap();
    let names: Vec<String> = db
        .prepare(
            "SELECT name FROM sqlite_master \
             WHERE type = 'trigger' AND name LIKE 'storage_fault_%'",
        )
        .unwrap()
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    for name in names {
        db.execute_batch(&format!("DROP TRIGGER {name}")).unwrap();
    }
}

/// Whether the device at `location` owes the account a delete of
/// `address`, read beside it.
fn owes_delete(location: &str, address: &str) -> bool {
    Connection::open(location)
        .unwrap()
        .query_row(
            "SELECT EXISTS (SELECT 1 FROM blob_deletes WHERE address = ?1)",
            params![address],
            |row| row.get(0),
        )
        .unwrap()
}

#[test]
fn a_picture_the_store_refused_is_on_no_device_after_later_writes() {
    let mut note = a_note_open_on_one_of_two_devices();
    refuse_writes(&note.location, RowWrite::Insert, "blobs", None);

    let refused = note.attach();
    let shown = note.here.note(&note.note_id).unwrap().attachments;
    note.write_on_and_close();

    assert!(refused.is_err(), "{refused:?}");
    let here = note.here.note(&note.note_id).unwrap();
    let there = note.there.note(&note.note_id).unwrap();
    assert_eq!(there.attachments, Vec::new(), "another device has it");
    assert_eq!(here.attachments, Vec::new(), "this device stored it");
    assert_eq!(shown, Vec::new(), "the open note shows the picture");
    assert_eq!(there.plaintext(), "sea");
    assert_eq!(there, here);
}

#[test]
fn a_picture_the_store_refused_to_take_off_stays_on_every_device() {
    let mut note = a_note_open_on_one_of_two_devices();
    let picture = note.attach().unwrap();
    refuse_writes(&note.location, RowWrite::Insert, "blob_deletes", None);

    let refused = note.here.remove_attachment(&note.note_id, &picture.hash);
    let shown = note.here.note(&note.note_id).unwrap().attachments;
    note.write_on_and_close();

    assert!(refused.is_err(), "{refused:?}");
    let here = note.here.note(&note.note_id).unwrap();
    let there = note.there.note(&note.note_id).unwrap();
    assert_eq!(there.attachments, vec![picture.clone()], "taken off there");
    assert_eq!(here.attachments, vec![picture.clone()], "taken off here");
    assert_eq!(shown, vec![picture], "the open note lost it");
    assert_eq!(there.plaintext(), "sea");
    assert_eq!(there, here);
}

#[test]
fn a_removal_the_store_takes_after_a_refused_one_queues_the_delete() {
    let mut note = a_note_open_on_one_of_two_devices();
    let picture = note.attach().unwrap();
    refuse_writes(&note.location, RowWrite::Insert, "blob_deletes", None);
    let refused = note.here.remove_attachment(&note.note_id, &picture.hash);
    note.pass_on_both();
    stop_refusing(&note.location);

    let removed = note.here.remove_attachment(&note.note_id, &picture.hash);

    assert!(refused.is_err(), "{refused:?}");
    assert!(removed.unwrap().changed, "the second removal wrote nothing");
    let shown = note.here.note(&note.note_id).unwrap().attachments;
    assert_eq!(shown, Vec::new());
    assert!(owes_delete(&note.location, &picture.hash));
}
