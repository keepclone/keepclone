package com.keepclone.backend.attachment.dto

/**
 * The shape every blob address has on the wire: a lowercase SHA-256 in hex.
 *
 * Unlike `RECORD_ID_PATTERN`, which is a tripwire over an id the server only
 * stores, this one describes something the server actually computes. An
 * upload is verified by hashing its bytes and comparing, so the algorithm is
 * load-bearing and named here rather than left to the column width: 64 hex
 * characters is what SHA-256 is, and a client that hashed something else would
 * find every upload refused.
 *
 * Hashing the *ciphertext* and not the plaintext, so that two accounts
 * encrypting one image produce different addresses and share no row
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md`). Recomputing it
 * is a checksum over opaque bytes and not a read of them: it tells this server
 * whether the address is the one those bytes have, and nothing else
 * (`doc/adr/0001-server-never-reads-note-content.md`).
 */
const val CIPHERTEXT_HASH_PATTERN = "^[0-9a-f]{64}$"

/** The digest the pattern above describes, as `MessageDigest` names it. */
const val CIPHERTEXT_HASH_ALGORITHM = "SHA-256"

/**
 * Why a blob call was refused.
 *
 * Codes rather than prose, for the reason the push refusals are codes: a
 * client acts on these -- `blob_not_found` says the bytes may still be on
 * their way and `blob_deleted` says to stop asking -- and a message that varied
 * with its wording would be an error type nothing could match on.
 */
const val BLOB_HASH_MALFORMED = "hash_malformed"
const val BLOB_HASH_MISMATCH = "hash_mismatch"
const val BLOB_TOO_LARGE = "blob_too_large"
const val BLOB_NOT_FOUND = "blob_not_found"
const val BLOB_DELETED = "blob_deleted"

/** What an upload answers with: the address it stored the bytes under. */
data class StoredBlobDto(
    val ciphertextHash: String,
    val sizeBytes: Int,
)
