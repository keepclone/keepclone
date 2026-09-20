use keepclone_crypto::RandomFailure;
use keepclone_crypto::record_ids::random_uuid_v4;

/// A random v4 UUID: a `client_change_id`, the idempotency key the server
/// stores a row under, or the id of a record this device creates, which
/// the server accepts only in this shape.
pub fn new_random_id() -> Result<String, RandomFailure> {
    random_uuid_v4()
}
