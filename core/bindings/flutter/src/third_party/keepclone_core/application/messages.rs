//! Attribute overrides for the scanned vocabulary: the generator merges
//! the attributes here onto the real items it expanded out of
//! `keepclone-core`, and keeps those items.
//!
//! One stub per enum `application/messages.rs` declares, including the
//! ones whose variants carry no data — those cross anyway, and listing
//! them all is what keeps the file mechanical and the guard in
//! `tests/vocabulary_stubs.rs` exact. Without a line here a foreign enum
//! with a data-carrying variant becomes an opaque handle and nothing
//! fails (`core/doc/architecture/bindings.md`).
//!
//! A struct needs one only when it carries a field the generator binds
//! as a handle, which a [`keepclone_core::SecretString`] is: the one at
//! the end of this file, which the same guard requires.

use flutter_rust_bridge::frb;

#[frb(non_opaque)]
pub enum Command {}

#[frb(non_opaque)]
pub enum Operation {}

#[frb(non_opaque)]
pub enum NoteAction {}

#[frb(non_opaque)]
pub enum Mark {}

#[frb(non_opaque)]
pub enum Reply {}

#[frb(non_opaque)]
pub enum Failure {}

#[frb(non_opaque)]
pub enum CoreEvent {}

#[frb(non_opaque)]
pub enum LogLevel {}

#[frb(non_opaque)]
pub enum Origin {}

#[frb(non_opaque)]
pub enum ViewSort {}

#[frb(non_opaque)]
pub enum NoteLayout {}

#[frb(non_opaque)]
pub enum ViewFilter {}

#[frb(non_opaque)]
pub enum PassEnded {}

#[frb(non_opaque)]
pub enum PassOutcome {}

#[frb(non_opaque)]
pub enum Delivery {}

#[frb(non_opaque)]
pub enum NoteColour {}

#[frb(non_opaque)]
pub enum CardCopyNotice {}

#[frb(non_opaque)]
pub enum LifecycleEvent {}

#[frb(non_opaque)]
pub enum UploadMover {}

#[frb(non_opaque)]
pub enum UploadAnswer {}

#[frb(non_opaque)]
pub enum CancelledUploads {}

#[frb(non_opaque)]
pub enum Activity {}

#[frb(non_opaque)]
pub enum Health {}

#[frb(non_opaque)]
pub enum Loudness {}

#[frb(non_opaque)]
pub enum Severity {}

#[frb(non_opaque)]
pub enum Remedy {}

#[frb(non_opaque)]
pub enum AtRisk {}

#[frb(non_opaque)]
pub enum AccountState {}

#[frb(non_opaque)]
pub enum RecordKind {}

#[frb(non_opaque)]
pub enum RowKind {}

#[frb(non_opaque)]
pub enum HoldReason {}

#[frb(non_opaque)]
pub enum NoticeCause {}

#[frb(non_opaque)]
pub enum Heading {}

#[frb(non_opaque)]
pub enum Phase {}

#[frb(non_opaque)]
pub enum NoAccountCause {}

#[frb(non_opaque)]
pub enum AddressVerdict {}

#[frb(non_opaque)]
pub enum LabelCoverage {}

// Its `authorization` is a `SecretString`, a handle, and a struct with a
// handle among its fields crosses as a handle itself unless told not to.
#[frb(non_opaque)]
pub struct UploadOrder {}
