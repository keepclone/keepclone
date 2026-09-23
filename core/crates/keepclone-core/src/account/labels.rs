//! The account records a shell edits: labels and device names, each
//! behind the pointer the settings record holds, and the copies a device
//! behind the horizon made of its notes.

use std::collections::{BTreeMap, BTreeSet};

use keepclone_document::{
    Devices, Document, LabelEntry, Labels, LoroDocument, MapRecord, Settings,
    editor,
};
use keepclone_sync::{Clock, Edited, Http, RecordType, new_random_id};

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
    /// the settings at it in the same write.
    pub fn create_label(
        &mut self,
        name: &str,
    ) -> Result<Option<String>, AccountError> {
        let now = self.seconds();
        let label_id = random_id()?;
        let (settings, labels_id) = self.adopted_labels_record()?;
        let mut labels = Labels::over(self.map_or_empty(&labels_id)?);
        let created = labels.create(&label_id, name, now)?;
        let settings_id = self.settings_id().to_owned();
        self.engine.write_records(&[
            (&settings_id, Edited::Settings(settings.record())),
            (&labels_id, Edited::Labels(labels.record())),
        ])?;
        Ok(created)
    }

    /// Renames a label; `false` for an empty name or one another label
    /// answers to. The write removes the name that was there, so it cuts
    /// the record's history.
    pub fn rename_label(
        &mut self,
        label_id: &str,
        name: &str,
    ) -> Result<bool, AccountError> {
        let now = self.seconds();
        self.edit_labels(Write::RemovesAName, |labels| {
            labels.rename(label_id, name, now)
        })
    }

    /// Trashing keeps the name on purpose: it is reversible, and the
    /// label comes back under it.
    pub fn trash_label(&mut self, label_id: &str) -> Result<(), AccountError> {
        let now = self.seconds();
        self.edit_labels(Write::KeepsEveryName, |labels| {
            labels.trash(label_id, now)
        })
    }

    pub fn restore_label(
        &mut self,
        label_id: &str,
    ) -> Result<(), AccountError> {
        let now = self.seconds();
        self.edit_labels(Write::KeepsEveryName, |labels| {
            labels.restore(label_id, now)
        })
    }

    /// Purges a label, and takes it and its aliases off every note that
    /// carries them, open ones included, in one write. The label's name
    /// is gone from the entry, so the write cuts the labels record's
    /// history and the name is in no row the account keeps. On an open
    /// note the ids come off as no undo step
    /// ([`keepclone_document::Session::strip_labels`]):
    /// no undo in its editor brings a purged id back.
    pub fn purge_label(&mut self, label_id: &str) -> Result<(), AccountError> {
        let now = self.seconds();
        let (Some(labels_id), mut labels) = self.labels_view()? else {
            return Ok(());
        };
        let carried = labels.purge(label_id, now)?;
        let mut stored: Vec<(String, LoroDocument)> = Vec::new();
        for note_id in self.engine.record_ids(RecordType::Note)? {
            if self.open_notes.contains_key(&note_id) {
                continue;
            }
            let mut note = self.stored_note(&note_id)?;
            note.stamp_commits_at(now);
            if editor::remove_labels(&mut note, &carried)?.changed {
                stored.push((note_id, note));
            }
        }
        let mut open = BTreeSet::new();
        for (note_id, session) in &mut self.open_notes {
            session.stamp_commits_at(now);
            if session.strip_labels(&carried)? {
                open.insert(note_id.clone());
            }
        }
        let mut edits =
            vec![(labels_id.as_str(), Edited::Labels(labels.record()))];
        for (note_id, note) in &stored {
            edits.push((note_id, Edited::Note(note)));
        }
        for (note_id, session) in &self.open_notes {
            if open.contains(note_id) {
                edits.push((note_id, Edited::Note(session.document())));
            }
        }
        let cutting = [labels_id.as_str()];
        Ok(self
            .engine
            .write_records_removing_a_name(&edits, &cutting)?)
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
        Ok(self.engine.write_records_removing_a_name(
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
    /// stores it; nothing when there is none. A write that takes a name
    /// out of the record cuts its history.
    fn edit_labels<T: Default>(
        &mut self,
        write: Write,
        edit: impl FnOnce(
            &mut Labels,
        ) -> Result<T, keepclone_document::DocumentError>,
    ) -> Result<T, AccountError> {
        let (Some(labels_id), mut labels) = self.labels_view()? else {
            return Ok(T::default());
        };
        let answer = edit(&mut labels)?;
        let edits = [(labels_id.as_str(), Edited::Labels(labels.record()))];
        let cutting: &[&str] = match write {
            Write::RemovesAName => &[labels_id.as_str()],
            Write::KeepsEveryName => &[],
        };
        self.engine.write_records_removing_a_name(&edits, cutting)?;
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

/// Whether a write takes a name out of the record it writes. One that
/// does cuts the record's history, so the name is in no row the account
/// keeps ([`keepclone_sync::SyncEngine::write_records_removing_a_name`]).
#[derive(Clone, Copy, PartialEq, Eq)]
enum Write {
    RemovesAName,
    KeepsEveryName,
}

fn random_id() -> Result<String, AccountError> {
    new_random_id().map_err(|_| AccountError::Random)
}
