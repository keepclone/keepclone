//! What a copy of a note carries that the note did not: the marks naming
//! what it is a copy of and why (ADR-0027), and its pictures written
//! again under the addresses its maker gives them (ADR-0014 §4).
//!
//! **Raw trait calls, not the editor's.** The editor's functions are a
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
use crate::model::{AttachmentRef, MetaKey, MetaValue};

/// Marks `document` as a copy of the note `of`, made for `cause`, and
/// ranks it at `rank` when there is one: `forked_from`, `copy_cause`,
/// then `rank` set, and one commit closing them.
pub fn mark_as_copy<D: Document>(
    document: &mut D,
    of: &str,
    cause: &str,
    rank: Option<String>,
) -> Result<(), DocumentError> {
    document.set_meta(MetaKey::ForkedFrom, MetaValue::Text(of.to_owned()))?;
    document.set_meta(MetaKey::CopyCause, MetaValue::Text(cause.to_owned()))?;
    if let Some(rank) = rank {
        document.set_meta(MetaKey::Rank, MetaValue::Text(rank))?;
    }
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
