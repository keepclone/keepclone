//! The account records as typed views over [`MapRecord`]: what a settings
//! key, a label entry or a device name means (ADR-0018). Each view reads
//! and writes its map and knows nothing of sync; two devices' writes merge
//! as the map merges, per key, by Loro's order (Lamport clock, then peer),
//! and no view compares timestamps.
//!
//! ```text
//! settings  the pointers to the labels and devices records, the trash
//!           window, the snapshot cadence, whether the recovery kit is saved
//! labels    label id -> active(name) | trashed(name) | merged(id) | purged
//! devices   device id -> name
//! ```
//!
//! [`MapRecord`]: crate::MapRecord

mod devices;
mod labels;
mod settings;

pub use devices::Devices;
pub use labels::{LabelEntry, Labels};
pub use settings::Settings;
