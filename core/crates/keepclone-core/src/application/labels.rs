//! The label commands, mapped onto the facade.
//!
//! **Nothing here folds a name to decide sameness.** Whether two names
//! are the same name is the document crate's rule — case folded, `ß`
//! expanded, accents kept — and it is deliberately not `name_order.rs`'s
//! fold, which strips accents so that "Zürich" files beside "Zurich". A
//! second sameness fold here would let a name be refused as a duplicate
//! by one rule and stored as a new label by the other. A search does
//! match through `name_order`'s fold, and only chooses what a list
//! draws: it refuses nothing and stores nothing. So for sameness this
//! file decides only what it can decide locally — a name that is blank,
//! a label id nothing resolves, a purge of a label outside the label
//! trash — and reads the rest off the answers `create_label` and
//! `rename_label` give, and which label holds a refused name off
//! `label_answering_to`.

use std::collections::BTreeSet;

use keepclone_document::{LabelEntry, Labels};
use keepclone_sync::{Clock, Http};

use super::messages::{
    CarriedLabel, Command, CoreEvent, Failure, Label, LabelCoverage, Reply,
};
use super::name_order::{compare_names, name_contains};
use super::{Application, active_carried, refusal, resolve_all};
use crate::account::{Account, AccountError, LabelPurge};

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// The labels a screen lists, in the order a reader expects.
    ///
    /// Merged and purged ids are no entry of their own: an alias is not
    /// a label anybody chose, and a purged one has no name left to draw.
    /// An alias is named in its survivor's `aliases` instead, so a view
    /// on it can follow the label it now is.
    pub(super) fn labels(&mut self) -> Reply {
        match self.account.labels_snapshot() {
            Ok(labels) => Reply::Labels {
                labels: listed(&labels),
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// The active labels whose name contains `query` by `name_order`'s
    /// fold, in the order [`Self::labels`] lists them. A read: it writes
    /// nothing and raises nothing.
    pub(super) fn labels_matching(&mut self, query: &str) -> Reply {
        match self.account.labels_snapshot() {
            Ok(labels) => Reply::Labels {
                labels: listed(&labels)
                    .into_iter()
                    .filter(|label| !label.trashed)
                    .filter(|label| name_contains(&label.name, query))
                    .collect(),
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Every active label, marked with how much of `note_ids` carries
    /// it. A read: it writes nothing and raises nothing.
    pub(super) fn labels_carried(&mut self, note_ids: &[String]) -> Reply {
        match self.carried_marks(note_ids) {
            Ok(labels) => Reply::LabelsCarried { labels },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// The marks, over one read of each note and one of the labels
    /// record: the list and every carried id are answered from that one
    /// snapshot.
    fn carried_marks(
        &mut self,
        note_ids: &[String],
    ) -> Result<Vec<CarriedLabel>, AccountError> {
        let held = self.held_labels(note_ids)?;
        let labels = self.account.labels_snapshot()?;
        let resolved = resolve_all(&labels, held.iter().flatten());
        let carriers: Vec<BTreeSet<String>> = held
            .iter()
            .map(|carried| active_carried(carried, &resolved).into_keys())
            .map(Iterator::collect)
            .collect();
        let marks = listed(&labels)
            .into_iter()
            .filter(|label| !label.trashed)
            .map(|label| CarriedLabel {
                coverage: coverage(&carriers, &label.id),
                id: label.id,
                name: label.name,
            })
            .collect();
        Ok(marks)
    }

    /// The label ids each named note this device holds carries, as the
    /// note stores them. A note named twice is read once, and a note the
    /// device does not hold is not counted: a selection can outlive a
    /// note another device deleted for good. A note in the trash or the
    /// archive is held like any other.
    fn held_labels(
        &mut self,
        note_ids: &[String],
    ) -> Result<Vec<BTreeSet<String>>, AccountError> {
        let named: BTreeSet<&String> = note_ids.iter().collect();
        let mut held = Vec::new();
        for note_id in named {
            match self.account.note(note_id) {
                Ok(note) => held.push(note.labels),
                Err(AccountError::NoSuchNote | AccountError::RecordDeleted) => {
                }
                Err(error) => return Err(error),
            }
        }
        Ok(held)
    }

    /// One [`CoreEvent::LabelsChanged`] when the entries differ from the
    /// ones it last said, and none when they do not.
    ///
    /// **Compared, never counted per write**: a trash of a label already
    /// in the trash moves nothing, a pull has no write to hook, and a
    /// merge `keep_labels` collapsed leaves the names a list reads as
    /// they were while the ids behind them moved. A read that fails says
    /// nothing and keeps what was said, so the next compare still sees
    /// the difference.
    pub(super) fn announce_labels(&mut self) -> Vec<CoreEvent> {
        let Ok(entries) = self.account.labels() else {
            return Vec::new();
        };
        if self.announced_labels.as_ref() == Some(&entries) {
            return Vec::new();
        }
        self.announced_labels = Some(entries);
        vec![CoreEvent::LabelsChanged]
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
            Ok(None) => self.name_refused(name, Failure::LabelNameEmpty),
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Renames the label. A name another label answers to is refused
    /// rather than merged into: a merge nobody asked for loses one of the
    /// two names, and there is no way back to it. A trashed label leaves
    /// the trash, active under the new name, with its id and its notes.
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
            Ok(false) => {
                let gone = Failure::NoSuchLabel {
                    label_id: label_id.to_owned(),
                };
                self.name_refused(name, gone)
            }
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Hides the label and keeps its name: trashing is reversible. A
    /// restore brings the label back under that name, a create of a name
    /// it answers to under the name as typed, and a rename under the new
    /// name.
    pub(super) fn trash_label(&mut self, label_id: &str) -> Reply {
        self.on_label(label_id, |account| account.trash_label(label_id))
    }

    pub(super) fn restore_label(&mut self, label_id: &str) -> Reply {
        self.on_label(label_id, |account| account.restore_label(label_id))
    }

    /// Deletes the label for good: it comes off every note that carried
    /// it, and its name leaves the labels record's history, so no row the
    /// account keeps still spells it (ADR-0018, B037).
    ///
    /// Only from the label trash, as the transaction that would purge it
    /// reads it ([`Account::purge_label`]): a label resolving to anything
    /// but a trashed one — never trashed, or restored since, here or on a
    /// device whose restore was pulled — is refused with
    /// [`Failure::LabelNotInTrash`] and nothing is written. An alias
    /// answers for the label it resolves to, and an id resolving to
    /// nothing, one already purged included, is `NoSuchLabel`.
    pub(super) fn purge_label(&mut self, label_id: &str) -> Reply {
        let failure = match self.account.purge_label(label_id) {
            Ok(LabelPurge::Done) => return Reply::Done,
            Ok(LabelPurge::NotInTrash) => Failure::LabelNotInTrash {
                label_id: label_id.to_owned(),
            },
            Ok(LabelPurge::NoSuchLabel) => Failure::NoSuchLabel {
                label_id: label_id.to_owned(),
            },
            Err(error) => refusal(error),
        };
        Reply::Refused { failure }
    }

    fn on_label(
        &mut self,
        label_id: &str,
        edit: impl FnOnce(&mut Account<H, C>) -> Result<(), AccountError>,
    ) -> Reply {
        if let Some(failure) = self.no_such_label(label_id) {
            return Reply::Refused { failure };
        }
        done(edit(&mut self.account))
    }

    /// The refusal for a name the account would not take, with the id of
    /// the label that answers to it, found by the document crate's rule
    /// and never by a fold here. The account answers only that the name
    /// was not taken; when no label answers to it, the refusal was for
    /// something else, and `otherwise` is what that was.
    fn name_refused(&mut self, name: &str, otherwise: Failure) -> Reply {
        let failure = match self.account.label_answering_to(name) {
            Ok(Some(label_id)) => Failure::LabelNameInUse {
                name: name.to_owned(),
                label_id,
            },
            Ok(None) => otherwise,
            Err(error) => refusal(error),
        };
        Reply::Refused { failure }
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

/// Whether the command is one of the five that write the labels record,
/// the only local commands after which the labels are compared.
pub(super) fn moves_the_labels(command: &Command) -> bool {
    matches!(
        command,
        Command::CreateLabel { .. }
            | Command::RenameLabel { .. }
            | Command::TrashLabel { .. }
            | Command::RestoreLabel { .. }
            | Command::PurgeLabel { .. }
    )
}

/// `Done` for an edit the account took, its refusal for one it did not.
fn done(edited: Result<(), AccountError>) -> Reply {
    match edited {
        Ok(()) => Reply::Done,
        Err(error) => Reply::Refused {
            failure: refusal(error),
        },
    }
}

/// How much of `carriers` holds `label_id`, counted in notes.
fn coverage(carriers: &[BTreeSet<String>], label_id: &str) -> LabelCoverage {
    let carrying = carriers
        .iter()
        .filter(|carried| carried.contains(label_id))
        .count();
    match carrying {
        0 => LabelCoverage::None,
        all if all == carriers.len() => LabelCoverage::All,
        _ => LabelCoverage::Some,
    }
}

/// The labels a list draws, in the order a reader expects, each naming
/// its aliases: all of it answered from the one snapshot.
fn listed(record: &Labels) -> Vec<Label> {
    let mut aliases = record.aliases_by_survivor();
    let mut labels: Vec<Label> = record
        .entries()
        .into_iter()
        .filter_map(|(id, entry)| {
            let own = aliases.remove(&id).unwrap_or_default();
            label(id, &entry, own)
        })
        .collect();
    labels.sort_by(|left, right| compare_names(&left.name, &right.name));
    labels
}

/// An entry as a list draws it, or nothing where a list draws none.
fn label(
    id: String,
    entry: &LabelEntry,
    aliases: BTreeSet<String>,
) -> Option<Label> {
    let (name, trashed) = match entry {
        LabelEntry::Active { name } => (name.clone(), false),
        LabelEntry::Trashed { name } => (name.clone(), true),
        LabelEntry::Merged { .. } | LabelEntry::Purged => return None,
    };
    let aliases = aliases.into_iter().collect();
    Some(Label {
        id,
        name,
        trashed,
        aliases,
    })
}
