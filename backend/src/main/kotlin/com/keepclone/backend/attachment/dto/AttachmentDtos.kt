package com.keepclone.backend.attachment.dto

import jakarta.validation.constraints.NotEmpty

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
 * client acts on these -- `blob_not_found` is what tells an uploading device
 * to re-upload rather than retry -- and a message that varied with its wording
 * would be an error type nothing could match on.
 */
const val BLOB_HASH_MALFORMED = "hash_malformed"
const val BLOB_HASH_MISMATCH = "hash_mismatch"
const val BLOB_TOO_LARGE = "blob_too_large"
const val BLOB_NOT_FOUND = "blob_not_found"
const val ACCOUNT_SEQ_MOVED = "account_seq_moved"

/** What an upload answers with: the address it stored the bytes under. */
data class StoredBlobDto(
    val ciphertextHash: String,
    val sizeBytes: Int,
)

/**
 * One blob in the stored set, named without any of its bytes.
 *
 * A byte count is not a read (`doc/adr/0014-...` r8): the server can say how
 * much an account is storing without opening anything. What it cannot say --
 * and what no field here will ever carry -- is which note a blob belongs to,
 * because that is readable only from an encrypted document.
 */
data class BlobSummaryDto(
    val ciphertextHash: String,
    val sizeBytes: Int,
)

/**
 * A page of the account's stored set.
 *
 * [nextAfter] is **absent from the JSON** when the listing is drained (the
 * service serializes with `non_null` inclusion). A caller reads a missing
 * value as "that was the last page", and otherwise sends it back to continue
 * strictly after the address it names.
 */
data class BlobPageDto(
    val blobs: List<BlobSummaryDto>,
    val nextAfter: String?,
)

/**
 * Blobs a device believes nothing references any more, and the account
 * position it worked that out from.
 *
 * [observedSeq] is the `seq` the proposing device had pulled up to when it
 * computed its reference set. The whole proposal is refused if the account has
 * allocated anything since, because a note another device wrote in that gap
 * carries references this device never saw -- rail 3 of
 * `doc/adr/0014-attachments-as-content-addressed-blobs.md`, which is
 * `accounts.last_seq` used as a compare-and-swap at account scope rather than
 * the per-record scope `push` already uses.
 *
 * A proposal and not a delete per hash: one transaction takes one rail-3 check
 * and answers once for what it did, where N calls would each need their own
 * compare-and-swap value and give no single answer describing the sweep.
 */
data class CollectBlobsRequest(
    val observedSeq: Long = 0,
    @field:NotEmpty val ciphertextHashes: List<String> = emptyList(),
)

/** The reason a proposed blob was kept rather than collected. */
const val BLOB_TOO_YOUNG = "too_young"

/**
 * One blob the server declined to remove, named so the caller can leave it
 * alone and try again later.
 *
 * [reason] is a stable code for the same reason a refused snapshot's is.
 */
data class KeptBlobDto(
    val ciphertextHash: String,
    val reason: String,
)

/**
 * What one proposal achieved.
 *
 * [collected] is what is gone. [kept] names what survived and why, which is
 * how a device learns that a blob it thinks is an orphan is merely young
 * rather than that its proposal failed -- the call is a 200, because part of
 * it succeeded, exactly as a partially refused push is.
 *
 * A hash in neither list is one the account no longer holds. There is nothing
 * to say about it: the caller wanted it gone and it is.
 */
data class CollectBlobsResponse(
    val collected: List<String>,
    val kept: List<KeptBlobDto>,
)
