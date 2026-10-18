//! The account records a shell edits: labels and device names, each
//! behind the pointer the settings record holds, and the copies a device
//! behind the horizon made of its notes.

use std::collections::{BTreeMap, BTreeSet};

use keepclone_document::{
    Devices, Document, LabelEntry, Labels, LoroDocument, MapRecord, Session,
    Settings, Timestamp, editor,
};
use keepclone_sync::{
    CheckedWrite, Clock, Edited, Http, RecordType, new_random_id,
};

use super::{Account, AccountError};

/// A copy of a note this device made because it came back further behind
/// than the account keeps (ADR-0027, ADR-0040). The shell tells the user
/// and acknowledges it; nothing asks.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ForkNotice {
    /// The note, now as the account holds it.
    pub note_id: String,
    /// The copy, holding what this device had of the note.
    pub copy_id: String,
    /// `horizon`.
    pub cause: String,
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Every label entry this build reads, by id. An id a note carries
    /// resolves through [`Account::resolve_label`].
    pub fn labels(
        &mut self,
    ) -> Result<BTreeMap<String, LabelEntry>, AccountError> {
        Ok(self.labels_view()?.1.entries())
    }

    /// Where a label id ends up: its entry, or the end of its aliases.
    pub fn resolve_label(
        &mut self,
        label_id: &str,
    ) -> Result<Option<(String, LabelEntry)>, AccountError> {
        Ok(self.labels_view()?.1.resolve(label_id))
    }

    /// The id of the label a typed name refers to, as the document crate
    /// folds names; `None` when none does.
    pub fn label_answering_to(
        &mut self,
        name: &str,
    ) -> Result<Option<String>, AccountError> {
        Ok(self.labels_view()?.1.answering_to(name))
    }

    /// The labels record as it reads now, for a caller resolving many
    /// ids: one read of the settings and the record, where each
    /// [`Account::resolve_label`] makes its own.
    pub(crate) fn labels_snapshot(&mut self) -> Result<Labels, AccountError> {
        Ok(self.labels_view()?.1)
    }

    /// Every id a note may carry for the label `label_id` resolves to:
    /// its own and its aliases'. Empty when it resolves to nothing.
    pub(super) fn carried_label_ids(
        &mut self,
        label_id: &str,
    ) -> Result<BTreeSet<String>, AccountError> {
        Ok(self.labels_view()?.1.carried_ids(label_id))
    }

    /// Creates a label, or restores a trashed one of that name, and
    /// answers its id; `None` for an empty name or an active one's. The
    /// first label of the account creates the labels record and points
    /// the settings at it in the same write. A restore cuts the labels
    /// record's history, as [`Account::restore_label`] does; a new label
    /// does not.
    pub fn create_label(
        &mut self,
        name: &str,
    ) -> Result<Option<String>, AccountError> {
        let now = self.seconds();
        let label_id = random_id()?;
        let (settings, labels_id) = self.adopted_labels_record()?;
        let mut labels = Labels::over(self.map_or_empty(&labels_id)?);
        let created = labels.create(&label_id, name, now)?;
        // An answer other than the minted id is a trashed label of that
        // name, brought back.
        let restored = created.as_ref().is_some_and(|id| *id != label_id);
        let cutting: &[&str] =
            if restored { &[labels_id.as_str()] } else { &[] };
        let settings_id = self.settings_id().to_owned();
        self.engine.write_records_cutting(
            &[
                (&settings_id, Edited::Settings(settings.record())),
                (&labels_id, Edited::Labels(labels.record())),
            ],
            cutting,
        )?;
        Ok(created)
    }

    /// Renames a label; `false` for an empty name, one another label
    /// answers to, or a label deleted for good. A trashed label leaves the
    /// trash under the new name. The write removes the name that was
    /// there, so it cuts the record's history.
    pub fn rename_label(
        &mut self,
        label_id: &str,
        name: &str,
    ) -> Result<bool, AccountError> {
        let now = self.seconds();
        self.cut_labels(|labels| labels.rename(label_id, name, now))
    }

    /// Trashing keeps the name on purpose: it is reversible, and a
    /// restore brings the label back under it. It cuts the record's
    /// history all the same, so a rename made at once on another device
    /// ends trashed under the typed name (ADR-0018).
    pub fn trash_label(&mut self, label_id: &str) -> Result<(), AccountError> {
        let now = self.seconds();
        self.cut_labels(|labels| labels.trash(label_id, now))
    }

    /// Takes a label out of the trash. It cuts the record's history, as a
    /// trash does.
    pub fn restore_label(
        &mut self,
        label_id: &str,
    ) -> Result<(), AccountError> {
        let now = self.seconds();
        self.cut_labels(|labels| labels.restore(label_id, now))
    }

    /// Purges a label from the label trash, and takes it and its aliases
    /// off every note that carries them, open ones included. The label's
    /// name is gone from the entry, so the write cuts the labels record's
    /// history and the name is in no row the account keeps. On an open
    /// note the ids come off as no undo step
    /// ([`keepclone_document::Session::strip_labels`]):
    /// no undo in its editor brings a purged id back.
    ///
    /// **The label's state, the labels record, the notes and every write
    /// are one transaction** ([`SyncEngine::checked_write`]): a label a
    /// pull restored is read restored and refused, never purged on a
    /// stale read. A label resolving to anything but a trashed one is
    /// [`LabelPurge::NotInTrash`], and one resolving to nothing — one already
    /// purged included — [`LabelPurge::NoSuchLabel`]; neither writes.
    /// The rows are what the transaction holds: an open note's ids come
    /// off in its session inside the closure, a rollback does not put
    /// them back, and the strip lands with the note's next write, as
    /// after any failed write to an open note.
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub fn purge_label(
        &mut self,
        label_id: &str,
    ) -> Result<LabelPurge, AccountError> {
        let now = self.seconds();
        let open_notes = &mut self.open_notes;
        self.engine.checked_write(|checked| {
            let (labels_id, mut labels) = labels_in(checked)?;
            match (labels.resolve(label_id), labels_id) {
                (Some((_, LabelEntry::Trashed { .. })), Some(labels_id)) => {
                    let carried = labels.purge(label_id, now)?;
                    let purging = Purging {
                        labels_id: &labels_id,
                        labels: &labels,
                        carried: &carried,
                        now,
                    };
                    purging.write(checked, open_notes)?;
                    Ok(LabelPurge::Done)
                }
                (Some(_), _) => Ok(LabelPurge::NotInTrash),
                (None, _) => Ok(LabelPurge::NoSuchLabel),
            }
        })
    }

    /// Every id the labels record says a note may no longer carry: each
    /// entry, alias or not, whose chain ends at a purge. Keyed on the
    /// purge and not on resolving to nothing: an id this device does not
    /// know may be a label it has not pulled yet. Read before a pull, for
    /// [`Account::strip_purged_after_pull`] to tell whether the pull
    /// purged anything, and before an undo or redo, for the press to keep
    /// them off ([`Account::edit_note`]).
    pub(super) fn purged_label_ids(
        &mut self,
    ) -> Result<BTreeSet<String>, AccountError> {
        Ok(purged_ids(&self.labels_snapshot()?))
    }

    /// Whether `label_id`, or the chain of aliases it starts, ends at a
    /// purge: an id no note may be given.
    pub(super) fn label_ends_at_purge(
        &mut self,
        label_id: &str,
    ) -> Result<bool, AccountError> {
        let ids = BTreeSet::from([label_id.to_owned()]);
        Ok(!self.labels_snapshot()?.purged_among(&ids).is_empty())
    }

    /// Takes every id that ends at a purge off the notes a pull may have
    /// put one on, as the purge would have (ADR-0018): a key put on by a
    /// device that had not pulled the purge is one its strip never saw.
    ///
    /// **Which notes it reads follows from what the pull did.** A pull
    /// that purged an id not purged before (one `purged_before` lacks)
    /// may have left it on any note, so every note is read; otherwise
    /// only the notes the pull brought, the only ones that can have
    /// gained a key. An account with no purge reads no note. `None` for
    /// `purged_before` is a read that failed, and counts as a purge
    /// arriving. An open note is stripped through its session outside
    /// undo, and marked for its editor to redraw.
    pub(super) fn strip_purged_after_pull(
        &mut self,
        purged_before: Option<&BTreeSet<String>>,
    ) -> Result<(), AccountError> {
        let received = self.engine.take_received_records();
        let labels = self.labels_snapshot()?;
        let note_ids = match sweep(purged_before, &purged_ids(&labels)) {
            Sweep::Nothing => return Ok(()),
            Sweep::Received => self.notes_among(&received)?,
            Sweep::Every => self.engine.record_ids(RecordType::Note)?,
        };
        let read = u64::try_from(note_ids.len()).unwrap_or(u64::MAX);
        self.notes_read_after_pulls =
            self.notes_read_after_pulls.saturating_add(read);
        let now = self.seconds();
        let engine = &mut self.engine;
        let stripped = strip_notes(
            &mut self.open_notes,
            &note_ids,
            now,
            |carried| labels.purged_among(carried),
            |note_id| match engine.read_note(note_id)? {
                Some(note) => Ok(Some(note)),
                None => Err(AccountError::NoSuchNote),
            },
        )?;
        self.changed_open_notes
            .extend(stripped.open.iter().cloned());
        let edits = note_edits(&stripped, &self.open_notes);
        if edits.is_empty() {
            return Ok(());
        }
        Ok(self.engine.write_records(&edits)?)
    }

    /// How many notes [`Account::strip_purged_after_pull`] has read since
    /// the account opened, open ones included: what its scope costs, for
    /// a measurement or a test to compare across a pass, as the engine's
    /// `documents_decoded` is for a keystroke.
    pub fn notes_read_after_pulls(&self) -> u64 {
        self.notes_read_after_pulls
    }

    /// The notes among `record_ids`, read from the rows and not from the
    /// documents.
    pub(super) fn notes_among(
        &mut self,
        record_ids: &BTreeSet<String>,
    ) -> Result<Vec<String>, AccountError> {
        if record_ids.is_empty() {
            return Ok(Vec::new());
        }
        let notes = self.engine.record_ids(RecordType::Note)?;
        Ok(notes
            .into_iter()
            .filter(|note_id| record_ids.contains(note_id))
            .collect())
    }

    /// Every device's name, by device id.
    pub fn device_names(
        &mut self,
    ) -> Result<BTreeMap<String, String>, AccountError> {
        let settings = Settings::over(self.settings_record()?);
        let Some(devices_id) = settings.devices_record_id() else {
            return Ok(BTreeMap::new());
        };
        Ok(Devices::over(self.map_or_empty(&devices_id)?).names())
    }

    /// Names a device; the first name creates the devices record and
    /// points the settings at it in the same write. The write removes the
    /// name that was there, so it cuts the record's history.
    pub fn rename_device(
        &mut self,
        device_id: &str,
        name: &str,
    ) -> Result<(), AccountError> {
        let now = self.seconds();
        let mut settings = Settings::over(self.settings_record()?);
        let candidate = random_id()?;
        let devices_id = settings.adopt_devices_record_id(&candidate, now)?;
        let mut devices = Devices::over(self.map_or_empty(&devices_id)?);
        devices.rename(device_id, name, now)?;
        let settings_id = self.settings_id().to_owned();
        Ok(self.engine.write_records_cutting(
            &[
                (&settings_id, Edited::Settings(settings.record())),
                (&devices_id, Edited::Devices(devices.record())),
            ],
            &[devices_id.as_str()],
        )?)
    }

    /// The copies forks made on this device, until acknowledged.
    pub fn fork_notices(&mut self) -> Result<Vec<ForkNotice>, AccountError> {
        Ok(self
            .engine
            .fork_notices()?
            .into_iter()
            .map(|notice| ForkNotice {
                note_id: notice.note_id,
                copy_id: notice.copy_id,
                cause: notice.cause,
            })
            .collect())
    }

    pub fn acknowledge_fork_notice(
        &mut self,
        copy_id: &str,
    ) -> Result<(), AccountError> {
        Ok(self.engine.acknowledge_fork_notice(copy_id)?)
    }

    /// The labels record the settings point at, and its entries; empty
    /// when there is none yet.
    fn labels_view(
        &mut self,
    ) -> Result<(Option<String>, Labels), AccountError> {
        let settings = Settings::over(self.settings_record()?);
        let Some(labels_id) = settings.labels_record_id() else {
            let empty = MapRecord::new(self.engine.peer());
            return Ok((None, Labels::over(empty)));
        };
        let labels = Labels::over(self.map_or_empty(&labels_id)?);
        Ok((Some(labels_id), labels))
    }

    /// The settings, pointed at a labels record, and that record's id.
    fn adopted_labels_record(
        &mut self,
    ) -> Result<(Settings, String), AccountError> {
        let mut settings = Settings::over(self.settings_record()?);
        let candidate = random_id()?;
        let now = self.seconds();
        let labels_id = settings.adopt_labels_record_id(&candidate, now)?;
        Ok((settings, labels_id))
    }

    /// Applies `edit` to the labels record the settings point at and
    /// stores it, marked as owing a cut of its history when the edit
    /// changed it; nothing when there is none. Every edit made through
    /// here is one that cuts
    /// ([`keepclone_sync::SyncEngine::write_records_cutting`] says why).
    fn cut_labels<T: Default>(
        &mut self,
        edit: impl FnOnce(
            &mut Labels,
        ) -> Result<T, keepclone_document::DocumentError>,
    ) -> Result<T, AccountError> {
        let (Some(labels_id), mut labels) = self.labels_view()? else {
            return Ok(T::default());
        };
        let answer = edit(&mut labels)?;
        let edits = [(labels_id.as_str(), Edited::Labels(labels.record()))];
        let cutting = [labels_id.as_str()];
        self.engine.write_records_cutting(&edits, &cutting)?;
        Ok(answer)
    }

    fn map_or_empty(
        &mut self,
        record_id: &str,
    ) -> Result<MapRecord, AccountError> {
        let peer = self.engine.peer();
        Ok(self
            .engine
            .read_map(record_id)?
            .unwrap_or_else(|| MapRecord::new(peer)))
    }
}

/// What a purge found in the transaction it wrote in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LabelPurge {
    Done,
    /// The label resolves to one that is not in the label trash.
    NotInTrash,
    /// The label resolves to nothing, one already purged included.
    NoSuchLabel,
}

/// The labels record's id, when the settings point at one, and its
/// entries, as the transaction reads them.
fn labels_in(
    checked: &CheckedWrite<'_>,
) -> Result<(Option<String>, Labels), AccountError> {
    let settings_id = checked.settings_id().to_owned();
    let settings = checked
        .map(&settings_id)?
        .unwrap_or_else(|| MapRecord::new(checked.peer()));
    let Some(labels_id) = Settings::over(settings).labels_record_id() else {
        let empty = MapRecord::new(checked.peer());
        return Ok((None, Labels::over(empty)));
    };
    let record = checked
        .map(&labels_id)?
        .unwrap_or_else(|| MapRecord::new(checked.peer()));
    Ok((Some(labels_id), Labels::over(record)))
}

/// A purge decided: the labels record with the entry purged, and the ids
/// that come off every note.
struct Purging<'a> {
    labels_id: &'a str,
    labels: &'a Labels,
    carried: &'a BTreeSet<String>,
    now: Timestamp,
}

impl Purging<'_> {
    /// The ids off every note, open ones through their sessions, and the
    /// labels record, in the transaction the purge was decided in.
    fn write(
        &self,
        checked: &mut CheckedWrite<'_>,
        open_notes: &mut BTreeMap<String, Session<LoroDocument>>,
    ) -> Result<(), AccountError> {
        let note_ids = checked.record_ids(RecordType::Note)?;
        let stripped = {
            let reading = &*checked;
            strip_notes(
                open_notes,
                &note_ids,
                self.now,
                |_| self.carried.clone(),
                |note_id| Ok(reading.document(note_id)?),
            )?
        };
        let mut edits =
            vec![(self.labels_id, Edited::Labels(self.labels.record()))];
        edits.extend(note_edits(&stripped, open_notes));
        Ok(checked.write_records(&edits, &[self.labels_id])?)
    }
}

/// Takes `strip(the ids a note carries)` off each note named, not yet
/// stored: a stored note on its own copy, read by `stored`, an open one
/// through its session outside undo. A note it takes nothing off is not
/// in the answer, and one `stored` answers none of is passed over.
fn strip_notes(
    open_notes: &mut BTreeMap<String, Session<LoroDocument>>,
    note_ids: &[String],
    now: Timestamp,
    strip: impl Fn(&BTreeSet<String>) -> BTreeSet<String>,
    mut stored: impl FnMut(&str) -> Result<Option<LoroDocument>, AccountError>,
) -> Result<Stripped, AccountError> {
    let mut stripped = Stripped::default();
    for note_id in note_ids {
        if let Some(session) = open_notes.get_mut(note_id) {
            session.stamp_commits_at(now);
            let ids = strip(&session.document().labels());
            if session.strip_labels(&ids)? {
                stripped.open.insert(note_id.clone());
            }
            continue;
        }
        let Some(mut note) = stored(note_id)? else {
            continue;
        };
        note.stamp_commits_at(now);
        let ids = strip(&note.labels());
        if editor::remove_labels(&mut note, &ids)?.changed {
            stripped.stored.push((note_id.clone(), note));
        }
    }
    Ok(stripped)
}

/// The notes a strip changed: stored ones as their new documents, open
/// ones by id, their documents being their sessions'.
#[derive(Default)]
struct Stripped {
    stored: Vec<(String, LoroDocument)>,
    open: BTreeSet<String>,
}

/// The edits storing what a strip changed.
fn note_edits<'a>(
    stripped: &'a Stripped,
    open_notes: &'a BTreeMap<String, Session<LoroDocument>>,
) -> Vec<(&'a str, Edited<'a>)> {
    let stored = stripped
        .stored
        .iter()
        .map(|(note_id, note)| (note_id.as_str(), Edited::Note(note)));
    let open = open_notes
        .iter()
        .filter(|(note_id, _)| stripped.open.contains(*note_id))
        .map(|(note_id, session)| {
            (note_id.as_str(), Edited::Note(session.document()))
        });
    stored.chain(open).collect()
}

/// Which notes a pull asks [`Account::strip_purged_after_pull`] to read.
#[derive(Debug, PartialEq, Eq)]
enum Sweep {
    /// Nothing is purged, so no note carries an id to take off.
    Nothing,
    /// The purges are the ones there were: only a note the pull brought
    /// can carry a key their strips never saw.
    Received,
    /// The pull purged an id: any note may carry it.
    Every,
}

fn sweep(
    purged_before: Option<&BTreeSet<String>>,
    purged_now: &BTreeSet<String>,
) -> Sweep {
    if purged_now.is_empty() {
        return Sweep::Nothing;
    }
    match purged_before {
        Some(before) if purged_now.is_subset(before) => Sweep::Received,
        _ => Sweep::Every,
    }
}

/// Every id among the record's entries whose chain ends at a purge.
fn purged_ids(labels: &Labels) -> BTreeSet<String> {
    let known = labels.entries().into_keys().collect();
    labels.purged_among(&known)
}

fn random_id() -> Result<String, AccountError> {
    new_random_id().map_err(|_| AccountError::Random)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(ids: &[&str]) -> BTreeSet<String> {
        ids.iter().map(|id| (*id).to_owned()).collect()
    }

    #[test]
    fn a_pull_that_purged_nothing_new_reads_only_the_notes_it_brought() {
        let before = ids(&["gone"]);

        let scope = sweep(Some(&before), &ids(&["gone"]));

        assert_eq!(scope, Sweep::Received);
    }

    #[test]
    fn a_pull_that_purged_an_id_reads_every_note() {
        let before = ids(&["gone"]);

        let scope = sweep(Some(&before), &ids(&["gone", "merged-into-it"]));

        assert_eq!(scope, Sweep::Every);
    }

    #[test]
    fn an_account_with_no_purge_reads_no_note() {
        assert_eq!(sweep(Some(&ids(&[])), &ids(&[])), Sweep::Nothing);
        assert_eq!(sweep(None, &ids(&[])), Sweep::Nothing);
    }

    #[test]
    fn a_purged_set_that_could_not_be_read_before_reads_every_note() {
        assert_eq!(sweep(None, &ids(&["gone"])), Sweep::Every);
    }
}
