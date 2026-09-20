//! The `Image` port and the rules around it: what a shell is asked about
//! a picture, and what stays in Rust.
//!
//! The port **measures, and nothing else**. Decoding for display,
//! downscaling and re-encoding are not here: this app re-encodes no
//! picture, and a bounded copy is what a shell's picker asks the platform
//! for. The byte cap, the pixel cap, the type sniffed from the leading
//! bytes and the address are rules, and a rule a shell could get wrong is
//! a rule written twice.
//!
//! Asynchronous because a browser's answer is: it loads the bytes into an
//! image element and waits for an event. `impl Future` rather than
//! `async fn`, for the reason `keepclone_sync::ports` gives — `async fn`
//! in a trait trips `async_fn_in_trait`, which `-D warnings` makes an
//! error.

use keepclone_crypto::blob_envelope::OVERHEAD_BYTES;

/// A picture's own pixel size, as its header declares it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PictureSize {
    pub width: u32,
    pub height: u32,
}

/// The bytes are not a picture this shell can measure.
///
/// Carries a message for a log rather than for a screen: a person can act
/// on "pick something else", and which magic bytes these were belongs in
/// a bug report.
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
#[error("the picture could not be measured: {reason}")]
pub struct ImageUnreadable {
    pub reason: String,
}

impl ImageUnreadable {
    pub fn new(reason: impl Into<String>) -> Self {
        Self {
            reason: reason.into(),
        }
    }
}

/// Measures a picture. The one port a shell fills for attachments.
pub trait Image {
    fn measure(
        &self,
        bytes: &[u8],
    ) -> impl Future<Output = Result<PictureSize, ImageUnreadable>>;
}

/// The largest blob the account stores, ciphertext and framing included
/// (ADR-0014).
pub const MAX_BLOB_BYTES: usize = 10 * 1024 * 1024;

/// What the blob envelope costs on top of the plaintext.
pub const ENVELOPE_OVERHEAD_BYTES: usize = OVERHEAD_BYTES;

/// The largest picture that still seals to a blob the account will take.
pub const MAX_PLAINTEXT_BYTES: usize = MAX_BLOB_BYTES - ENVELOPE_OVERHEAD_BYTES;

/// The most pixels a picture may have, whatever it weighs.
///
/// Bytes are not pixels: the byte cap alone lets a two-megabyte PNG
/// declare twenty thousand by twenty thousand, which is 1.6 GB of RGBA
/// that no device holds and that a phone browser dies trying to rather
/// than refusing. This is one 256 MiB frame at four bytes a pixel — it
/// clears a 5K screenshot and a 48-megapixel camera file, and refuses
/// that PNG six times over.
///
/// Google Keep refuses nothing by pixels: it takes the original and
/// serves downscaled copies, which its server can make because it reads
/// the picture. This one never reads one (ADR-0001) and re-encodes
/// nothing, so every device decodes the original and the weakest of them
/// is what the cap is set for.
pub const MAX_PIXELS: u64 = 1 << 26;

/// What the leading bytes say these are, or `None` for something no
/// shell here can draw.
///
/// Sniffed from the bytes and never believed from a caller: the answer
/// travels on the note's record and a sibling device reads it.
///
/// A HEIC or an AVIF falls through to `None` on purpose — a phone hands
/// one over as readily as a JPEG and neither shell can draw one, so
/// admitting it would put an entry on the record that every device shows
/// as a broken tile.
pub fn sniff_media_type(bytes: &[u8]) -> Option<&'static str> {
    const PNG: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    const JPEG: &[u8] = &[0xff, 0xd8, 0xff];
    const GIF87: &[u8] = b"GIF87a";
    const GIF89: &[u8] = b"GIF89a";
    const BMP: &[u8] = b"BM";

    if bytes.starts_with(PNG) {
        return Some("image/png");
    }
    if bytes.starts_with(JPEG) {
        return Some("image/jpeg");
    }
    if bytes.starts_with(GIF87) || bytes.starts_with(GIF89) {
        return Some("image/gif");
    }
    if is_webp(bytes) {
        return Some("image/webp");
    }
    if bytes.starts_with(BMP) {
        return Some("image/bmp");
    }
    None
}

/// WebP is the one that is not a prefix: `RIFF`, four bytes of length,
/// then `WEBP`.
fn is_webp(bytes: &[u8]) -> bool {
    bytes.starts_with(b"RIFF") && bytes.len() >= 12 && &bytes[8..12] == b"WEBP"
}
