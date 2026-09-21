//! The label commands, mapped onto the facade.
//!
//! **Nothing here folds a name.** Whether two names are the same name is
//! the document crate's rule — case folded, `ß` expanded, accents kept —
//! and it is deliberately not `name_order.rs`'s fold, which strips
//! accents so that "Zürich" files beside "Zurich". A second fold here
//! would let a name be refused as a duplicate by one rule and stored as a
//! new label by the other. So this file decides only what it can decide
//! locally — a name that is blank, a label id nothing resolves — and
//! reads the rest off the answers `create_label` and `rename_label` give.

use keepclone_document::LabelEntry;
use keepclone_sync::{Clock, Http};

use super::messages::{Failure, Label, Reply};
use super::name_order::compare_names;
use super::{Application, refusal};
use crate::account::{Account, AccountError};

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// The labels a screen lists, in the order a reader expects.
    ///
    /// Merged and purged ids are in no list: an alias is not a label
    /// anybody chose, and a purged one has no name left to draw.
    pub(super) fn labels(&mut self) -> Reply {
        let entries = match self.account.labels() {
            Ok(entries) => entries,
            Err(error) => {
                return Reply::Refused {
                    failure: refusal(error),
                };
            }
        };
        let mut labels: Vec<Label> = entries
            .into_iter()
            .filter_map(|(id, entry)| label(id, &entry))
            .collect();
        labels.sort_by(|left, right| compare_names(&left.name, &right.name));
        Reply::Labels { labels }
    }

    /// Creates the label, or brings back the trashed one that already
    /// answers to the name, under the id it always had and with the notes
    /// that carried it.
    pub(super) fn create_label(&mut self, name: &str) -> Reply {
        if name.trim().is_empty() {
            return Reply::Refused {
                failure: Failure::LabelNameEmpty,
            };
        }
        match self.account.create_label(name) {
            Ok(Some(label_id)) => Reply::LabelCreated { label_id },
            Ok(None) => Reply::Refused {
                failure: Failure::LabelNameInUse {
                    name: name.to_owned(),
                },
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Renames the label. A name another label answers to is refused
    /// rather than merged into: a merge nobody asked for loses one of the
    /// two names, and there is no way back to it.
    pub(super) fn rename_label(&mut self, label_id: &str, name: &str) -> Reply {
        if name.trim().is_empty() {
            return Reply::Refused {
                failure: Failure::LabelNameEmpty,
            };
        }
        if let Some(failure) = self.no_such_label(label_id) {
            return Reply::Refused { failure };
        }
        match self.account.rename_label(label_id, name) {
            Ok(true) => Reply::Done,
            Ok(false) => Reply::Refused {
                failure: Failure::LabelNameInUse {
                    name: name.to_owned(),
                },
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Hides the label and keeps its name: trashing is reversible, and
    /// the label comes back under what it was called.
    pub(super) fn trash_label(&mut self, label_id: &str) -> Reply {
        self.on_label(label_id, |account| account.trash_label(label_id))
    }

    pub(super) fn restore_label(&mut self, label_id: &str) -> Reply {
        self.on_label(label_id, |account| account.restore_label(label_id))
    }

    /// Deletes the label for good: it comes off every note that carried
    /// it, and its name leaves the labels record's history, so no row the
    /// account keeps still spells it (ADR-0018, B037).
    pub(super) fn purge_label(&mut self, label_id: &str) -> Reply {
        self.on_label(label_id, |account| account.purge_label(label_id))
    }

    fn on_label(
        &mut self,
        label_id: &str,
        edit: impl FnOnce(&mut Account<H, C>) -> Result<(), AccountError>,
    ) -> Reply {
        if let Some(failure) = self.no_such_label(label_id) {
            return Reply::Refused { failure };
        }
        match edit(&mut self.account) {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// The refusal for an id the account resolves to nothing, and `None`
    /// where it resolves. A read that will not read is left to the edit
    /// itself, which answers it with the error it met.
    fn no_such_label(&mut self, label_id: &str) -> Option<Failure> {
        match self.account.resolve_label(label_id) {
            Ok(Some(_)) => None,
            Ok(None) => Some(Failure::NoSuchLabel {
                label_id: label_id.to_owned(),
            }),
            Err(_) => None,
        }
    }
}

/// An entry as a list draws it, or nothing where a list draws none.
fn label(id: String, entry: &LabelEntry) -> Option<Label> {
    let (name, trashed) = match entry {
        LabelEntry::Active { name } => (name.clone(), false),
        LabelEntry::Trashed { name } => (name.clone(), true),
        LabelEntry::Merged { .. } | LabelEntry::Purged => return None,
    };
    Some(Label { id, name, trashed })
}
