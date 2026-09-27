//! The settings a shell reads and writes, in the two halves the type
//! names: the account's, which ride the settings record, and this
//! device's, which live in its own rows and reach nobody else.
//!
//! **No shell reaches a setting by a string key.** A key is a name two
//! layers have to agree on without a compiler between them, and the one
//! that decides which notes the trash shows is not a place for that.
//! This device's own settings are `meta` rows under a name, and each name
//! is a [`DeviceSettingKey`] carrying the type its row holds, so a row
//! read or written as another setting's type does not compile.
//!
//! A number is bounded rather than drawn from a closed set: the core
//! refuses nothing a person could sensibly mean, and which three windows
//! and which four cadences a screen offers stays the shell's menu. Adding
//! a fifth must not be a change to the core.

use std::marker::PhantomData;

use keepclone_sync::{Clock, Http};
use serde::Serialize;
use serde::de::DeserializeOwned;

use super::messages::{
    AccountSettings, DeviceSettings, Failure, NoteLayout, Reply, Settings,
    ViewSort,
};
use super::views::Standing;
use super::{Application, refusal};
use crate::account::trash_window_start;

/// One of this device's `meta` rows, and the type its value is written
/// as.
struct DeviceSettingKey<T> {
    name: &'static str,
    holds: PhantomData<T>,
}

impl<T> DeviceSettingKey<T> {
    const fn named(name: &'static str) -> Self {
        Self {
            name,
            holds: PhantomData,
        }
    }
}

/// The order this device draws its list in.
const NOTE_SORT: DeviceSettingKey<ViewSort> =
    DeviceSettingKey::named("note_sort");

/// How this device lays its list out.
const NOTE_LAYOUT: DeviceSettingKey<NoteLayout> =
    DeviceSettingKey::named("note_layout");

/// The order a list is drawn in until this device chooses another — the
/// one the shipped client opens on.
const DEFAULT_NOTE_SORT: ViewSort = ViewSort::LastEdited {
    oldest_first: false,
};

/// The layout a list is drawn in until this device chooses another —
/// the one Keep and the shipped client open on.
const DEFAULT_NOTE_LAYOUT: NoteLayout = NoteLayout::Grid;

/// A trash window of no days would take a note away the moment it was
/// trashed, which is not a trash; past a year it is a window nothing
/// would ever act on.
const LEAST_TRASH_WINDOW_DAYS: i64 = 1;
const MOST_TRASH_WINDOW_DAYS: i64 = 365;

/// A cadence of no seconds seals on every keystroke, and an hour is
/// longer than an edit may sit on one device while the app is open.
const LEAST_SNAPSHOT_CADENCE_SECONDS: i64 = 1;
const MOST_SNAPSHOT_CADENCE_SECONDS: i64 = 60 * 60;

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    pub(super) fn settings(&mut self) -> Reply {
        let account = match self.account_settings() {
            Ok(settings) => settings,
            Err(failure) => return Reply::Refused { failure },
        };
        Reply::Settings {
            settings: Settings {
                account,
                device: DeviceSettings {
                    note_sort: self.note_sort(),
                    note_layout: self.note_layout(),
                },
            },
        }
    }

    pub(super) fn set_trash_window_days(&mut self, days: u32) -> Reply {
        let days = match bounded(
            days,
            LEAST_TRASH_WINDOW_DAYS,
            MOST_TRASH_WINDOW_DAYS,
        ) {
            Ok(days) => days,
            Err(failure) => return Reply::Refused { failure },
        };
        match self.account.set_trash_window_days(days) {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    pub(super) fn set_snapshot_cadence_seconds(
        &mut self,
        seconds: u32,
    ) -> Reply {
        let seconds = match bounded(
            seconds,
            LEAST_SNAPSHOT_CADENCE_SECONDS,
            MOST_SNAPSHOT_CADENCE_SECONDS,
        ) {
            Ok(seconds) => seconds,
            Err(failure) => return Reply::Refused { failure },
        };
        match self.account.set_snapshot_cadence_seconds(seconds) {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    pub(super) fn mark_recovery_kit_saved(&mut self) -> Reply {
        match self.account.mark_recovery_kit_saved() {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Stores the order this device draws its list in. It is written as
    /// the vocabulary's own JSON, so the value that comes back is the one
    /// that went in whatever the enum grows.
    pub(super) fn set_note_sort(&mut self, sort: &ViewSort) -> Reply {
        self.set_device_setting(&NOTE_SORT, sort, "a sort order")
    }

    /// Stores how this device lays its list out, as the sort is stored.
    pub(super) fn set_note_layout(&mut self, layout: NoteLayout) -> Reply {
        self.set_device_setting(&NOTE_LAYOUT, &layout, "a layout")
    }

    /// One of this device's settings, written into its `meta` row as the
    /// vocabulary's own JSON.
    fn set_device_setting<T: Serialize>(
        &mut self,
        key: &DeviceSettingKey<T>,
        value: &T,
        what: &str,
    ) -> Reply {
        let Ok(stored) = serde_json::to_string(value) else {
            return Reply::Refused {
                failure: Failure::Internal {
                    message: format!("{what} that will not serialize"),
                },
            };
        };
        match self.account.set_device_meta(key.name, &stored) {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// How many notes a window of `days` would stop showing that the one
    /// in force still shows.
    ///
    /// **Nothing under the current window counts**, however long the
    /// proposed one is: the warning a settings screen draws is about what
    /// shortening it takes away, and a longer window takes nothing.
    pub(super) fn trash_due_under(&mut self, days: u32) -> Reply {
        let days = match bounded(
            days,
            LEAST_TRASH_WINDOW_DAYS,
            MOST_TRASH_WINDOW_DAYS,
        ) {
            Ok(days) => days,
            Err(failure) => return Reply::Refused { failure },
        };
        let showing_after = self.trash_window_start();
        let proposed_after = trash_window_start(self.account.seconds(), days);
        let listings = match self.account.notes() {
            Ok(listings) => listings,
            Err(error) => {
                return Reply::Refused {
                    failure: refusal(error),
                };
            }
        };
        let count = listings
            .iter()
            .filter_map(|listing| Standing::of(&listing.note).trashed_at)
            .filter(|at| *at >= showing_after && *at < proposed_after)
            .count();
        Reply::TrashDueUnder {
            count: u32::try_from(count).unwrap_or(u32::MAX),
        }
    }

    /// The order this device draws its list in.
    ///
    /// **A value this build cannot read falls back rather than refusing**
    /// — the same rule the trash window follows. A list drawn in the
    /// wrong order is a nuisance; a list that will not draw is not.
    pub(super) fn note_sort(&mut self) -> ViewSort {
        self.device_setting(&NOTE_SORT).unwrap_or(DEFAULT_NOTE_SORT)
    }

    /// How this device lays its list out, falling back as the sort does.
    fn note_layout(&mut self) -> NoteLayout {
        self.device_setting(&NOTE_LAYOUT)
            .unwrap_or(DEFAULT_NOTE_LAYOUT)
    }

    /// One of this device's settings as it was written, `None` when none
    /// was or when this build cannot read what was.
    fn device_setting<T: DeserializeOwned>(
        &mut self,
        key: &DeviceSettingKey<T>,
    ) -> Option<T> {
        self.account
            .device_meta(key.name)
            .ok()
            .flatten()
            .and_then(|stored| serde_json::from_str(&stored).ok())
    }

    fn account_settings(&mut self) -> Result<AccountSettings, Failure> {
        let trash_window_days =
            self.account.trash_window_days().map_err(refusal)?;
        let snapshot_cadence_seconds =
            self.account.snapshot_cadence_seconds().map_err(refusal)?;
        let recovery_kit_saved =
            self.account.recovery_kit_saved().map_err(refusal)?;
        Ok(AccountSettings {
            trash_window_days: narrow(trash_window_days),
            snapshot_cadence_seconds: narrow(snapshot_cadence_seconds),
            recovery_kit_saved,
        })
    }
}

/// The value as the record stores it, or the bounds it was outside, so a
/// shell can say what it should have sent.
fn bounded(value: u32, least: i64, most: i64) -> Result<i64, Failure> {
    let value = i64::from(value);
    if value < least || value > most {
        return Err(Failure::OutOfRange { value, least, most });
    }
    Ok(value)
}

/// A setting the record carries as an `i64` as the vocabulary carries it.
/// Every bound above is well inside a `u32`, so only a record written by
/// something else could reach this.
fn narrow(value: i64) -> u32 {
    u32::try_from(value).unwrap_or(u32::MAX)
}
