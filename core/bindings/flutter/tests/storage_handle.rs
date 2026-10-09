//! The `CoreStorage` handle's refusals, by the kind a Dart caller
//! switches on.

use keepclone_flutter::api::{CoreStorage, CoreStorageErrorKind};

/// SQLite's unnamed temporary database stands for storage that cannot
/// carry the write-ahead log: it answers `delete`.
#[test]
fn the_handle_refuses_storage_without_the_log_by_its_own_kind() {
    let refused = CoreStorage::open(String::new());

    let Err(refusal) = refused else {
        panic!("expected the open to be refused");
    };
    assert_eq!(refusal.kind, CoreStorageErrorKind::JournalModeRefused);
    assert!(refusal.message.contains("delete"), "{}", refusal.message);
}
