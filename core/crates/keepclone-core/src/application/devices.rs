//! The device commands. Two of them reach the server, because the list
//! of devices is the server's and only the names are the account's; both
//! are parked on their calls (`calls.rs`), and what their answers mean is
//! here.
//!
//! **A revoke names the row id the listing carries, never the device's
//! own id.** They are two different ids on the same row, and a shell
//! handed only one of them would have to guess. The row id is what the
//! server's path takes; the device id is what a name is stored under, and
//! what a device that enrols again comes back as.

use keepclone_sync::{Answer, Clock, Http, Request};

use super::messages::{Device, Failure, Reply};
use super::{Application, refusal};
use crate::account::DeviceListing;

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// Names a device. The write takes the name that was there out of the
    /// record's history, so the account keeps no row spelling it.
    pub(super) fn rename_device(
        &mut self,
        device_id: &str,
        name: &str,
    ) -> Reply {
        match self.account.rename_device(device_id, name) {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// A revocation's list answered: its call to send, or the refusal
    /// that ends it before anything is revoked.
    ///
    /// **The device that is asking cannot revoke itself.** Signing this
    /// device out empties this database and keeps the notes, which is a
    /// different act with a different warning; revoking is about the
    /// other devices on the list. Which row is this device's is the
    /// core's own answer, by the id it holds, and not the server's flag
    /// (`is_this_device`). The list is read first, so a row the
    /// account does not hold is answered rather than sent — and nothing
    /// is revoked on the way to finding that out. A row revoked elsewhere
    /// between the two calls answers the second one's 404, as
    /// [`Failure::NoSuchDevice`] too.
    pub(super) fn revocation(
        &mut self,
        device_row_id: &str,
        answer: Answer,
    ) -> Result<Request, Failure> {
        let listings =
            self.account.devices_answered(answer).map_err(refusal)?;
        let Some(listing) =
            listings.iter().find(|listing| listing.id == device_row_id)
        else {
            return Err(Failure::NoSuchDevice {
                device_row_id: device_row_id.to_owned(),
            });
        };
        if self.is_this_device(listing)? {
            return Err(Failure::ThisDeviceCannotBeRevoked);
        }
        Ok(self.account.revoke_device_request(device_row_id))
    }

    /// Whether `listing` is the device asking: the row carrying the id
    /// this database holds, whatever the server flags.
    ///
    /// **The server's `current` decides only where no id is held**, on
    /// a database that moved here from another account without a
    /// sign-out, or one a start over bound from the kept keys. Read
    /// beside the id, the flag would let a wrong server
    /// stop a revoke of another device; it is the only word left where
    /// the id is gone.
    fn is_this_device(&self, listing: &DeviceListing) -> Result<bool, Failure> {
        let held = self.account.own_device_id().map_err(refusal)?;
        Ok(match held {
            Some(own) => own == listing.device_id,
            None => listing.current,
        })
    }
}

pub(super) fn device(listing: &DeviceListing) -> Device {
    Device {
        id: listing.id.clone(),
        device_id: listing.device_id.clone(),
        name: listing.name.clone(),
        created_at: listing.created_at.clone(),
        last_seen_at: listing.last_seen_at.clone(),
        current: listing.current,
    }
}
