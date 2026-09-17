//! `LoroDocument`, the one implementation of [`crate::Document`], and
//! `MapRecord`, an account record as a map: the only module that names
//! `loro`. A second CRDT behind the traits is a sibling of this directory
//! and nothing outside it changes.

mod body;
mod document;
mod horizon;
mod map_record;
mod sets;
mod tags;

pub use document::LoroDocument;
pub use map_record::{MapRecord, MapValue, Rebuild, ReplayedEntries};
