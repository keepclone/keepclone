//! A note as the card a list draws — and sizes, before it lays it out —
//! and its pictures as both the card and the editor plan them.

use std::collections::BTreeMap;

use keepclone_document::{AttachmentRef, Note};

use super::messages::{Card, CardAttachment, CardCopyNotice, Delivery, Notice};
use super::preview::{PreviewBounds, preview_of};
use super::views::Standing;
use crate::account::{AttachmentStanding, UndeliveredAttachments};
use crate::colour::note_colour;

/// Every note a standing notice names, with the mark its card draws: the
/// card input that is not in any note, read from the ledger once per
/// answer as the pictures' standing is.
pub(super) type KeptCopies = BTreeMap<String, CardCopyNotice>;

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
    pictures: &AttachmentStanding,
    copies: &KeptCopies,
) -> Card {
    Card {
        id: id.to_owned(),
        title: note.title.clone(),
        preview: preview_of(note, bounds),
        // The note's own flag in every view, the trash included: the
        // sections come from the view's counts, and a restore brings the
        // flag back.
        pinned: standing.pinned,
        archived: standing.archived,
        colour: note_colour(note.colour.as_deref()),
        labels,
        shows_checkboxes: note.show_checkboxes,
        attachments: attachments_of(&note.attachments, pictures),
        copy_notice: copies.get(id).copied(),
    }
}

/// The marks the notices answer: the note of each, then the copy of
/// each, so a note that is both is marked as the copy.
pub(super) fn kept_copies(notices: &[Notice]) -> KeptCopies {
    let mut copies = KeptCopies::new();
    for notice in notices {
        copies.insert(notice.note_id.clone(), CardCopyNotice::HasKeptCopy);
    }
    for notice in notices {
        copies.insert(notice.copy_id.clone(), CardCopyNotice::KeptCopy);
    }
    copies
}

/// A note's attachments as the collage plans them, on a card and in the
/// editor alike: one function, so the two cannot come to disagree.
///
/// **Whether each is a drawable picture is the core's answer**, not a
/// prefix test each shell re-invents: two shells that disagreed about it
/// would pack two different collages for one note. Its delivery is
/// answered against `pictures`, which the caller reads once for the
/// whole answer and never once per attachment.
///
/// **A picture the account deleted that this device holds no bytes for
/// is left out** (ADR-0014, "What a device draws"): no tile, no glyph,
/// and the collage packed as if the note did not name it. The list this
/// answers is what is drawn, never the note's own — see
/// `core/doc/architecture/attachments.md`, "The list a card draws is not
/// the note's list".
pub(super) fn attachments_of(
    attachments: &[AttachmentRef],
    pictures: &AttachmentStanding,
) -> Vec<CardAttachment> {
    attachments
        .iter()
        .filter(|attachment| !pictures.deleted.contains(&attachment.hash))
        .map(|attachment| CardAttachment {
            hash: attachment.hash.clone(),
            mime: attachment.mime.clone(),
            is_image: is_image(&attachment.mime),
            width: attachment.width,
            height: attachment.height,
            delivery: delivery_of(&attachment.hash, &pictures.undelivered),
        })
        .collect()
}

/// An address this device holds no pending row for is one it owes the
/// account nothing for, whoever sealed it.
fn delivery_of(hash: &str, undelivered: &UndeliveredAttachments) -> Delivery {
    if undelivered.too_large.contains(hash) {
        Delivery::TooLarge
    } else if undelivered.owed.contains(hash) {
        Delivery::Owed
    } else {
        Delivery::Delivered
    }
}

fn is_image(mime: &str) -> bool {
    mime.starts_with("image/")
}
