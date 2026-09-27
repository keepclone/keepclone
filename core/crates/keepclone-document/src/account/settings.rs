use crate::document::DocumentError;
use crate::loro::{MapRecord, MapValue, ReplayedEntries};
use crate::model::Timestamp;

const LABELS_RECORD_ID: &str = "labels_record_id";
const DEVICES_RECORD_ID: &str = "devices_record_id";
const TRASH_WINDOW_DAYS: &str = "trash_window_days";
const SNAPSHOT_CADENCE_SECONDS: &str = "snapshot_cadence_seconds";
const RECOVERY_KIT_SAVED: &str = "recovery_kit_saved";

/// The account's settings record: where the labels and devices records
/// live, and the account-wide choices.
///
/// Nothing is written until something is chosen: reading a default writes
/// nothing, and choosing the value already in force writes nothing, so an
/// account that never changed a setting has no settings record to point
/// at (`doc/security.md`).
pub struct Settings {
    record: MapRecord,
}

impl Settings {
    /// Days a trashed note is kept when the account never said.
    pub const DEFAULT_TRASH_WINDOW_DAYS: i64 = 7;
    /// Seconds a record stays quiet before it is sealed, when the account
    /// never said.
    pub const DEFAULT_SNAPSHOT_CADENCE_SECONDS: i64 = 5;

    pub fn over(record: MapRecord) -> Self {
        Self { record }
    }

    pub fn record(&self) -> &MapRecord {
        &self.record
    }

    pub fn into_record(self) -> MapRecord {
        self.record
    }

    /// The labels record's id, absent until a device created or adopted
    /// one.
    pub fn labels_record_id(&self) -> Option<String> {
        self.text(LABELS_RECORD_ID)
    }

    pub fn devices_record_id(&self) -> Option<String> {
        self.text(DEVICES_RECORD_ID)
    }

    /// The labels record's id in force: the one the settings already
    /// point at, or `candidate`, written, when they point nowhere. A
    /// device adopts the first id it sees and mints one (a random
    /// `candidate`) only when it has seen none.
    pub fn adopt_labels_record_id(
        &mut self,
        candidate: &str,
        at: Timestamp,
    ) -> Result<String, DocumentError> {
        self.adopt(LABELS_RECORD_ID, candidate, at)
    }

    /// As [`Settings::adopt_labels_record_id`], for the devices record.
    pub fn adopt_devices_record_id(
        &mut self,
        candidate: &str,
        at: Timestamp,
    ) -> Result<String, DocumentError> {
        self.adopt(DEVICES_RECORD_ID, candidate, at)
    }

    pub fn trash_window_days(&self) -> i64 {
        self.integer(TRASH_WINDOW_DAYS)
            .unwrap_or(Self::DEFAULT_TRASH_WINDOW_DAYS)
    }

    /// The window as the record stores it: `None` when no device chose
    /// one, `Some(None)` for a value that is not a number of days.
    ///
    /// [`Settings::trash_window_days`] answers the week for both, which
    /// is right for what a view hides and wrong for what a purge
    /// destroys: a value this build cannot read may be a longer window.
    pub fn stored_trash_window_days(&self) -> Option<Option<i64>> {
        match self.record.get(TRASH_WINDOW_DAYS)? {
            MapValue::Integer(days) => Some(Some(days)),
            _ => Some(None),
        }
    }

    pub fn set_trash_window_days(
        &mut self,
        days: i64,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        if days == self.trash_window_days() {
            return Ok(());
        }
        self.record
            .set(TRASH_WINDOW_DAYS, Some(MapValue::Integer(days)), at)
    }

    pub fn snapshot_cadence_seconds(&self) -> i64 {
        self.integer(SNAPSHOT_CADENCE_SECONDS)
            .unwrap_or(Self::DEFAULT_SNAPSHOT_CADENCE_SECONDS)
    }

    /// The cadence the account chose, `None` when it never chose one: a
    /// host's own default stands then, not this record's.
    pub fn chosen_snapshot_cadence_seconds(&self) -> Option<i64> {
        self.integer(SNAPSHOT_CADENCE_SECONDS)
    }

    pub fn set_snapshot_cadence_seconds(
        &mut self,
        seconds: i64,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        if seconds == self.snapshot_cadence_seconds() {
            return Ok(());
        }
        let value = Some(MapValue::Integer(seconds));
        self.record.set(SNAPSHOT_CADENCE_SECONDS, value, at)
    }

    /// Whether any device recorded the recovery kit as saved.
    pub fn recovery_kit_saved(&self) -> bool {
        self.record.get(RECOVERY_KIT_SAVED) == Some(MapValue::Bool(true))
    }

    /// Records the kit as saved. There is no way to write false: a
    /// concurrent write of the key can only be another true, so the
    /// answer converges on every device.
    pub fn mark_recovery_kit_saved(
        &mut self,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        if self.recovery_kit_saved() {
            return Ok(());
        }
        let value = Some(MapValue::Bool(true));
        self.record.set(RECOVERY_KIT_SAVED, value, at)
    }

    /// Writes back what a rebuild took off this device: what it chose for
    /// every key the cut does not hold a change for. Each value goes
    /// through the method that owns the key, so a pointer the cut already
    /// carries stays adopted and the recovery kit is never unmarked.
    ///
    /// The settings hold no name and so are never cut; a cut arriving for
    /// them is rebuilt like any other map.
    pub fn replay(
        &mut self,
        replayed: &ReplayedEntries,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        for (key, value) in replayed {
            match (key.as_str(), value) {
                (LABELS_RECORD_ID, Some(MapValue::Text(id))) => {
                    self.adopt_labels_record_id(id, at)?;
                }
                (DEVICES_RECORD_ID, Some(MapValue::Text(id))) => {
                    self.adopt_devices_record_id(id, at)?;
                }
                (TRASH_WINDOW_DAYS, Some(MapValue::Integer(days))) => {
                    self.set_trash_window_days(*days, at)?;
                }
                (SNAPSHOT_CADENCE_SECONDS, Some(MapValue::Integer(sec))) => {
                    self.set_snapshot_cadence_seconds(*sec, at)?;
                }
                (RECOVERY_KIT_SAVED, Some(MapValue::Bool(true))) => {
                    self.mark_recovery_kit_saved(at)?;
                }
                _ => {}
            }
        }
        Ok(())
    }

    fn adopt(
        &mut self,
        key: &str,
        candidate: &str,
        at: Timestamp,
    ) -> Result<String, DocumentError> {
        if let Some(existing) = self.text(key) {
            return Ok(existing);
        }
        let value = Some(MapValue::Text(candidate.to_owned()));
        self.record.set(key, value, at)?;
        Ok(candidate.to_owned())
    }

    fn text(&self, key: &str) -> Option<String> {
        match self.record.get(key) {
            Some(MapValue::Text(text)) => Some(text),
            _ => None,
        }
    }

    fn integer(&self, key: &str) -> Option<i64> {
        match self.record.get(key) {
            Some(MapValue::Integer(number)) => Some(number),
            _ => None,
        }
    }
}
