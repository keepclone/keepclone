//! A note as the card a list draws — and sizes, before it lays it out.

use keepclone_document::{AttachmentRef, MetaKey, Note};

use super::messages::{Card, CardAttachment};
use super::preview::{PreviewBounds, preview_of};
use super::views::{Standing, text};

/// The card for a note, with the label names the strip draws already
/// resolved and ordered, and its standing already read.
///
/// The body does not cross: what a card's height depends on is its title,
/// its preview, its labels and its pictures' dimensions, and a shell that
/// had to parse a body to lay a card out would be reading the note twice.
pub(super) fn card_of(
    id: &str,
    note: &Note,
    standing: &Standing,
    labels: Vec<String>,
    bounds: &PreviewBounds,
) -> Card {
    Card {
        id: id.to_owned(),
        title: note.title.clone(),
        preview: preview_of(note, bounds),
        pinned: standing.pinned,
        colour: text(note, MetaKey::Colour).map(str::to_owned),
        labels,
        shows_checkboxes: note.shows_checkboxes(),
        attachments: note.attachments.iter().map(attachment_of).collect(),
    }
}

/// One attachment as the collage plans it.
///
/// **Whether it is a drawable picture is the core's answer**, not a
/// prefix test each shell re-invents: two shells that disagreed about it
/// would pack two different collages for one note.
fn attachment_of(attachment: &AttachmentRef) -> CardAttachment {
    CardAttachment {
        hash: attachment.hash.clone(),
        mime: attachment.mime.clone(),
        is_image: is_image(&attachment.mime),
        width: attachment.width,
        height: attachment.height,
    }
}

fn is_image(mime: &str) -> bool {
    mime.starts_with("image/")
}
