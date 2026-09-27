//! The server's own limit on one blob, read from `/server/info` and kept
//! on the device, so a picture over it is refused before it is sealed.
//!
//! **Read once per open session, as the first call of the first
//! transfer pass.** An operator changes the number by hand, if ever, so
//! one small anonymous request per launch learns a raised limit and a
//! lowered one alike; asking on every pass would be a request every few
//! seconds for nothing. **Kept in `meta`**, so an account opened offline
//! still refuses against the last number the server said rather than the
//! default.
//!
//! **The read is not an attempt the status reads.** It goes without the
//! bearer to the one endpoint exempt from the floor, so its answer can
//! say nothing about the session or the build: a 401 or a 426 there
//! signs nothing out and stops nothing. An answer that is not a usable
//! 200 writes nothing, and the next pass asks again.

use crate::SyncError;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::Answer;
use crate::ports::{Carries, Clock, Http, Method, Request};
use crate::wire::{
    DEFAULT_MAX_BLOB_BYTES, SERVER_INFO_PATH, SERVICE, ServerLimits,
};

/// The `meta` row the number lives in: bytes of the sealed blob, in
/// decimal. A move to another account drops `meta` with everything else,
/// so the number never outlives the server that said it.
const MAX_BLOB_BYTES_KEY: &str = "max_blob_bytes";

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// The largest blob the account stores, ciphertext and framing
    /// included: the number the server said last, or
    /// [`DEFAULT_MAX_BLOB_BYTES`] before it has said one.
    ///
    /// A row this build cannot read is taken as never written, which is
    /// what it would be had the read that wrote it failed.
    pub fn max_blob_bytes(&self) -> Result<u64, SyncError> {
        let kept = self.storage.get(MAX_BLOB_BYTES_KEY)?;
        Ok(kept
            .and_then(|row| row.parse::<u64>().ok())
            .unwrap_or(DEFAULT_MAX_BLOB_BYTES))
    }

    /// Whether this session still owes the read.
    pub(crate) fn owes_limits_read(&self) -> bool {
        !self.limits_read
    }

    /// The read: anonymous and without the version header, as the shell
    /// sends it before enrolment.
    pub(crate) fn limits_request(&self) -> Request {
        Request {
            method: Method::Get,
            url: format!("{}{SERVER_INFO_PATH}", self.config.base_url),
            headers: Vec::new(),
            body: Vec::new(),
            carries: Carries::Nothing,
        }
    }

    /// What the read came back with: a usable 200 is kept, and marks the
    /// read done for this session; anything else changes nothing.
    pub(crate) fn limits_answered(
        &mut self,
        answer: Answer,
    ) -> Result<(), SyncError> {
        let Some(max_blob_bytes) = usable(answer) else {
            return Ok(());
        };
        let value = max_blob_bytes.to_string();
        self.storage.set(MAX_BLOB_BYTES_KEY, &value)?;
        self.limits_read = true;
        Ok(())
    }
}

/// The number a 200 names, the default when it names none; `None` for
/// every answer that is not a 200 whose body reads as the server's own.
///
/// **The server's own is the one naming [`SERVICE`]**, as enrolment
/// asks. Any JSON a proxy or a captive portal answers 200 with would
/// otherwise read as a server naming no number: the default would
/// overwrite a smaller kept one and end the session's read, and a
/// picture between the two would be sealed and lost to a 413.
fn usable(answer: Answer) -> Option<u64> {
    let response = answer.ok().filter(|response| response.status == 200)?;
    let limits: ServerLimits = serde_json::from_slice(&response.body).ok()?;
    if limits.service != SERVICE {
        return None;
    }
    Some(limits.max_blob_bytes.unwrap_or(DEFAULT_MAX_BLOB_BYTES))
}
