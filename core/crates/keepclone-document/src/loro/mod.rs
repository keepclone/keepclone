//! `LoroDocument`: the one implementation of [`crate::Document`], and
//! the only module that names `loro`. A second CRDT behind the trait is
//! a sibling of this directory and nothing outside it changes.

mod body;
mod document;
mod sets;
mod tags;

pub use document::LoroDocument;
