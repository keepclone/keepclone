use std::collections::BTreeMap;

use crate::document::DocumentError;
use crate::loro::{MapRecord, MapValue};
use crate::model::Timestamp;

/// The account's device names, keyed by device id. A name nothing on the
/// server's device list matches is never shown, so an entry is never
/// removed.
pub struct Devices {
    record: MapRecord,
}

impl Devices {
    pub fn over(record: MapRecord) -> Self {
        Self { record }
    }

    pub fn record(&self) -> &MapRecord {
        &self.record
    }

    pub fn into_record(self) -> MapRecord {
        self.record
    }

    pub fn name(&self, device_id: &str) -> Option<String> {
        match self.record.get(device_id) {
            Some(MapValue::Text(name)) => Some(name),
            _ => None,
        }
    }

    /// Every named device, in device id order.
    pub fn names(&self) -> BTreeMap<String, String> {
        self.record
            .entries()
            .into_iter()
            .filter_map(|(id, value)| match value {
                MapValue::Text(name) => Some((id, name)),
                _ => None,
            })
            .collect()
    }

    /// Names a device, trimmed. The name already in force writes nothing.
    pub fn rename(
        &mut self,
        device_id: &str,
        name: &str,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        let value = Some(MapValue::Text(name.trim().to_owned()));
        self.record.set(device_id, value, at)
    }
}
