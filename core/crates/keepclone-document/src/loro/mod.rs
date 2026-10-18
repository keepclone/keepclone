//! `LoroDocument`, the one implementation of [`crate::Document`], and
//! `MapRecord`, an account record as a map: the only module that names
//! `loro`. A second CRDT behind the traits is a sibling of this directory
//! and nothing outside it changes. A note's fields are stored as
//! registers (`registers.rs`), and nothing outside this directory names
//! one.

mod body;
mod document;
mod horizon;
mod map_record;
mod operations;
mod registers;
mod sets;
mod tags;
mod version;

pub use document::LoroDocument;
pub use map_record::{MapRecord, MapValue, Rebuild, ReplayedEntries};
pub use version::{peers_in_version, same_version};
