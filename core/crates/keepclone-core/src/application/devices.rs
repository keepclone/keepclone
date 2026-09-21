//! The device commands. Two of them reach the server, because the list
//! of devices is the server's and only the names are the account's.
//!
//! **A revoke names the row id the listing carries, never the device's
//! own id.** They are two different ids on the same row, and a shell
//! handed only one of them would have to guess. The row id is what the
//! server's path takes; the device id is what a name is stored under, and
//! what a device that enrols again comes back as.

use keepclone_sync::{Clock, Http};

use super::messages::{CoreEvent, Device, Failure, Reply};
use super::{Application, refusal};
use crate::account::DeviceListing;

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    pub(super) async fn devices(&mut self) -> (Reply, Vec<CoreEvent>) {
        let reply = match self.account.devices().await {
            Ok(listings) => Reply::Devices {
                devices: listings.iter().map(device).collect(),
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        };
        (reply, Vec::new())
    }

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

    /// Signs a device out for good.
    ///
    /// **The device that is asking cannot revoke itself.** Signing this
    /// device out empties this database and keeps the notes, which is a
    /// different act with a different warning; revoking is about the
    /// other devices on the list. The list is read first, so a row the
    /// account does not hold is answered rather than sent — and nothing
    /// is revoked on the way to finding that out.
    pub(super) async fn revoke_device(
        &mut self,
        device_row_id: &str,
    ) -> (Reply, Vec<CoreEvent>) {
        let listings = match self.account.devices().await {
            Ok(listings) => listings,
            Err(error) => {
                return (
                    Reply::Refused {
                        failure: refusal(error),
                    },
                    Vec::new(),
                );
            }
        };
        let Some(listing) =
            listings.iter().find(|listing| listing.id == device_row_id)
        else {
            return (
                Reply::Refused {
                    failure: Failure::NoSuchDevice {
                        device_row_id: device_row_id.to_owned(),
                    },
                },
                Vec::new(),
            );
        };
        if listing.current {
            return (
                Reply::Refused {
                    failure: Failure::ThisDeviceCannotBeRevoked,
                },
                Vec::new(),
            );
        }
        let reply = match self.account.revoke_device(device_row_id).await {
            Ok(true) => Reply::Done,
            Ok(false) => Reply::Refused {
                failure: Failure::NoSuchDevice {
                    device_row_id: device_row_id.to_owned(),
                },
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        };
        (reply, Vec::new())
    }
}

fn device(listing: &DeviceListing) -> Device {
    Device {
        id: listing.id.clone(),
        device_id: listing.device_id.clone(),
        name: listing.name.clone(),
        created_at: listing.created_at.clone(),
        last_seen_at: listing.last_seen_at.clone(),
        current: listing.current,
    }
}
