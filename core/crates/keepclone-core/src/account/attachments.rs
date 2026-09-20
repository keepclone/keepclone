//! A note's pictures through the account: bytes in, an entry on the note
//! and a sealed blob on the device; bytes out, opened here.
//!
//! **The order of the checks is the design.** The size first, so forty
//! megabytes never reach a decoder; then the type, sniffed from the
//! leading bytes and never believed from a caller, because it travels on
//! the record and a sibling reads it; then the dimensions, which ADR-0034
//! requires of every `image/*` entry and which double as proof the bytes
//! decode; then the pixel count, which only the dimensions can answer.
//!
//! Nothing here is a [`super::NoteOperation`]: an operation a shell can
//! run with an arbitrary string would put an address on a note with no
//! bytes behind it, which is the one thing content addressing cannot
//! recover from.

use keepclone_crypto::blob_envelope::{open_blob, seal_blob};
use keepclone_document::{AttachmentRef, Edit};
use keepclone_sync::{BlobState, Clock, Downloaded, Http};

use super::{Account, AccountError, TransferOutcome};
use crate::image::{Image, MAX_PIXELS, MAX_PLAINTEXT_BYTES, sniff_media_type};

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Attaches `bytes` to an open note: measured, refused or sealed, and
    /// the entry added to the note — the blob and the edit that names it
    /// in one transaction.
    ///
    /// The note is the one already open, as every other edit's is, so a
    /// closed note is [`AccountError::NoteNotOpen`]. Returns the entry as
    /// it now stands on the record.
    ///
    /// Refuses with [`AccountError::AttachmentTooLarge`] for bytes over
    /// either cap and [`AccountError::PictureUnreadable`] for something
    /// no shell here can draw — before anything is sealed or written, so
    /// a refusal costs the note nothing.
    pub async fn attach_picture(
        &mut self,
        note_id: &str,
        bytes: &[u8],
        image: &impl Image,
    ) -> Result<AttachmentRef, AccountError> {
        let size = self.describe_picture(bytes, image).await?;
        let sealed = seal_blob(self.engine.keyring(), bytes)
            .map_err(|error| AccountError::Record(error.to_string()))?;
        let reference = AttachmentRef {
            hash: sealed.address.clone(),
            mime: size.media_type.to_owned(),
            width: Some(size.width),
            height: Some(size.height),
        };
        let now = self.seconds();
        let session = self
            .open_notes
            .get_mut(note_id)
            .ok_or(AccountError::NoteNotOpen)?;
        session.stamp_commits_at(now);
        session.add_attachment(&reference)?;
        self.engine.write_note_with_blob(
            note_id,
            session.document(),
            &sealed.address,
            &sealed.bytes,
        )?;
        Ok(reference)
    }

    /// Takes the entry off an open note and queues the blob's delete in
    /// the same transaction, unless a note still names the address
    /// (ADR-0014 §5).
    pub fn remove_attachment(
        &mut self,
        note_id: &str,
        address: &str,
    ) -> Result<Edit, AccountError> {
        let now = self.seconds();
        let session = self
            .open_notes
            .get_mut(note_id)
            .ok_or(AccountError::NoteNotOpen)?;
        session.stamp_commits_at(now);
        let edit = session.remove_attachment(address)?;
        self.engine.write_note_removing_blob(
            note_id,
            session.document(),
            address,
        )?;
        Ok(edit)
    }

    /// The picture at `address`, opened: this device's bytes, or one
    /// download for what it does not hold.
    ///
    /// Every way this can fail is a variant a shell shows differently:
    /// [`AccountError::BlobNotYetStored`] draws the reserved space and
    /// asks again, [`AccountError::BlobDeleted`] does not.
    ///
    /// Asking also puts the address on what a transfer pass fetches, so
    /// a device that keeps only what it draws gets the bytes without
    /// this call being made a second time.
    pub async fn attachment_bytes(
        &mut self,
        address: &str,
    ) -> Result<Vec<u8>, AccountError> {
        if let Some(sealed) = self.engine.blob_bytes(address)? {
            return self.open_held(&sealed);
        }
        if self.engine.blob_state(address)? == Some(BlobState::DeletedOnAccount)
        {
            return Err(AccountError::BlobDeleted {
                address: address.to_owned(),
            });
        }
        match self.engine.download_blob(address).await? {
            Downloaded::Bytes(sealed) => self.open_held(&sealed),
            Downloaded::NotYetStored => Err(AccountError::BlobNotYetStored {
                address: address.to_owned(),
            }),
            Downloaded::Deleted => Err(AccountError::BlobDeleted {
                address: address.to_owned(),
            }),
            Downloaded::AddressMismatch { actual } => {
                Err(AccountError::BlobAddressMismatch {
                    expected: address.to_owned(),
                    actual,
                })
            }
            Downloaded::Ended(ended) => Err(ended.into()),
        }
    }

    /// One transfer pass: what the notes no longer name is let go of,
    /// what the account has not got is sent, and what this device has
    /// not got is fetched.
    ///
    /// Beside [`Account::sync_pass`] and never inside it (ADR-0014 §7).
    /// When it is due is the shell's to decide; this runs one.
    pub async fn transfer_pass(
        &mut self,
    ) -> Result<TransferOutcome, AccountError> {
        Ok(self.engine.transfer_pass().await?.into())
    }

    /// The user asked for a sync: every picture the account refused as
    /// too large is owed again, and no address is still waiting out a
    /// back-off.
    pub fn retry_refused_attachments(&mut self) -> Result<(), AccountError> {
        Ok(self.engine.retry_refused_blobs()?)
    }

    /// How many pictures the notes on this device name and it holds no
    /// bytes for: what a sync screen says. A count, because an entry
    /// carries no size.
    pub fn attachments_not_on_device(&mut self) -> Result<usize, AccountError> {
        Ok(self.engine.attachments_not_on_device()?)
    }

    fn open_held(&mut self, sealed: &[u8]) -> Result<Vec<u8>, AccountError> {
        open_blob(self.engine.keyring(), sealed).map_err(|error| {
            AccountError::PictureUnreadable {
                reason: error.to_string(),
            }
        })
    }

    /// The three questions asked of raw bytes, in the order that keeps a
    /// decoder away from what a cap already refuses.
    async fn describe_picture(
        &self,
        bytes: &[u8],
        image: &impl Image,
    ) -> Result<DescribedPicture, AccountError> {
        if bytes.len() > MAX_PLAINTEXT_BYTES {
            return Err(AccountError::AttachmentTooLarge {
                size_bytes: bytes.len(),
                limit_bytes: MAX_PLAINTEXT_BYTES,
            });
        }
        let media_type = sniff_media_type(bytes).ok_or_else(|| {
            AccountError::PictureUnreadable {
                reason: "not a picture any shell here draws".to_owned(),
            }
        })?;
        let size = image.measure(bytes).await.map_err(|error| {
            AccountError::PictureUnreadable {
                reason: error.reason,
            }
        })?;
        if size.width == 0 || size.height == 0 {
            return Err(AccountError::PictureUnreadable {
                reason: "the picture has no area to lay out".to_owned(),
            });
        }
        let pixels = u64::from(size.width) * u64::from(size.height);
        if pixels > MAX_PIXELS {
            return Err(AccountError::PictureTooManyPixels {
                pixels,
                limit_pixels: MAX_PIXELS,
            });
        }
        Ok(DescribedPicture {
            media_type,
            width: size.width,
            height: size.height,
        })
    }
}

/// Bytes that have been looked at and may be attached.
struct DescribedPicture {
    media_type: &'static str,
    width: u32,
    height: u32,
}
