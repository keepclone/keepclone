//! What a copy of a note carries that the note did not: the marks naming
//! what it is a copy of and why (ADR-0027), and its pictures written
//! again under the addresses its maker gives them (ADR-0014 §4).
//!
//! **Plain trait calls, not the editor's.** The editor's functions are a
//! shell's edits: they skip a value already held and close an [`Edit`].
//! A copy is written by the sync layer from a fork's state, and its
//! change history is part of what it is: the order the attachment
//! entries carry is the order they were written in (ADR-0034). So these
//! make exactly the calls listed, in that order, with the commits listed,
//! and decide nothing — when to copy, why, and which picture gets a new
//! address are the caller's.
//!
//! [`Edit`]: crate::Edit

use crate::document::{Document, DocumentError};
use crate::model::{AttachmentRef, CopyOrigin, FieldWrite};
use crate::rank::Rank;

/// Marks `document` as a copy, of the note and for the cause `origin`
/// names, and ranks it at `rank`: the origin (its note, then its cause),
/// then the rank, and one commit closing them.
pub fn mark_as_copy<D: Document>(
    document: &mut D,
    origin: CopyOrigin,
    rank: Rank,
) -> Result<(), DocumentError> {
    document.write_field(FieldWrite::Copy(origin))?;
    document.write_field(FieldWrite::Rank(rank))?;
    document.commit();
    Ok(())
}

/// Writes every attachment entry of `document` again, in the order it
/// stood in, under the hash `readdress` answers for the entry's own:
/// every entry removed first, then each added back with its own commit,
/// so the order its tags carry is the order they were written in. An
/// entry `readdress` answers `None` for is left off, with no add and no
/// commit. The first error, `readdress`'s own or the document's, stops
/// the rewrite where it stands.
pub fn rewrite_attachments<D, E>(
    document: &mut D,
    mut readdress: impl FnMut(&str) -> Result<Option<String>, E>,
) -> Result<(), E>
where
    D: Document,
    E: From<DocumentError>,
{
    let entries = document.attachments();
    for entry in &entries {
        document.remove_attachment(&entry.hash)?;
    }
    for entry in entries {
        let Some(hash) = readdress(&entry.hash)? else {
            continue;
        };
        document.add_attachment(&AttachmentRef { hash, ..entry })?;
        document.commit();
    }
    Ok(())
}
