package com.keepclone.backend.account.dto

import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.Size
import java.time.Instant
import java.util.UUID

/**
 * A new account and the only copy of its first API key.
 *
 * The key is never retrievable again -- the server keeps a hash. A client that
 * loses this response has to mint a fresh key from a device that is already
 * enrolled.
 */
data class CreateAccountResponse(
    val accountId: UUID,
    val apiKey: String,
)

/**
 * A ceiling on the wrapped keyring, generous by two orders of magnitude.
 *
 * Two wraps of a keyring come to well under a kilobyte, and the format's room
 * to grow is a handful more wraps -- so this refuses an account using its one
 * unbounded row as free storage, and refuses nothing a client would ever
 * legitimately send. It is a size check and not a format check: the server
 * still never looks inside.
 */
private const val KEY_MATERIAL_MAX_LENGTH = 16384

/**
 * The account's wrapped keyring, exactly as some client wrote it.
 *
 * A string rather than an embedded JSON object, deliberately: the server
 * relays a document it does not parse, and typing it as a string is what stops
 * a future Jackson version from re-serializing it into something that no
 * longer authenticates (`doc/encryption.md`).
 */
data class KeyMaterialResponse(
    val materialJson: String,
)

data class StoreKeyMaterialRequest(
    @field:NotBlank
    @field:Size(max = KEY_MATERIAL_MAX_LENGTH)
    val materialJson: String,
)

/**
 * How many things of one kind an account holds, and what they cost.
 *
 * Its own type rather than the port's `StorageFigures`, which carries the
 * same pair: the port is what two slices agree on and this is what the wire
 * promises, and they change for different reasons. A quota field added to
 * the first must not appear on the second by having forgotten to stop it.
 */
data class StorageFiguresDto(val count: Long, val bytes: Long)

/**
 * What an account is storing, in the two forms it stores anything.
 *
 * Separate figures rather than one number, because they grow for different
 * reasons and a user looking at a full account needs to know which: history
 * accumulates a version at a time and attachments arrive a megabyte at a
 * time. [totalBytes] is their sum and the figure the account's storage
 * limit is enforced against.
 *
 * [limitBytes] is that limit and [limitUntil] when it lapses, **both absent
 * from the JSON** when nothing bounds the account (`non_null` inclusion), so
 * a client reads a missing limit as "unlimited" rather than as zero.
 * [limitUntil] is absent too for a limit that does not lapse -- one the
 * account holds for good, or the deployment's default -- and after it the
 * account falls back to that default
 * (`doc/adr/0035-an-accounts-storage-is-bounded.md`).
 *
 * **Not the size of a note including its attachments, and no field here
 * will ever be.** That needs to know which blobs a record references, which
 * is readable only from an encrypted document
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r4,
 * `doc/adr/0001-server-never-reads-note-content.md`). A client joins the
 * per-record figures on `POST /sync/records:fetch` with the blob sizes it
 * gets from `GET /attachment/blobs`, charging a deduplicated blob to every
 * note that references it -- so per-note figures deliberately do not sum to
 * [totalBytes], and the surface rendering them says so.
 */
data class AccountStorageResponse(
    val snapshots: StorageFiguresDto,
    val blobs: StorageFiguresDto,
    val totalBytes: Long,
    val limitBytes: Long? = null,
    val limitUntil: Instant? = null,
)
