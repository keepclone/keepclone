package com.keepclone.backend.sync.dto

import jakarta.validation.Valid
import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.NotEmpty
import jakarta.validation.constraints.Pattern
import jakarta.validation.constraints.Size
import java.util.UUID

/**
 * The shape every record id has on the wire: a lowercase version-4 UUID.
 *
 * Stated as a rule rather than left to convention because it is a
 * **uniformity** requirement, not a parsing convenience. Clients derive some
 * record ids and mint the rest, and an id shaped unlike its neighbours is a
 * landmark a host could pick out of a database dump without decrypting
 * anything -- which is exactly what deriving those ids exists to prevent
 * (`doc/adr/0018-records-on-the-wire.md`).
 *
 * **A schema tripwire, not a security control.** It refuses a malformed id
 * loudly instead of storing it, and that is all: a client set on marking a
 * record can push a constant that satisfies this pattern perfectly. The
 * guarantee is built client-side, where the ids are generated; this only
 * stops the accident. See `doc/security.md`.
 *
 * Applied to pushes alone. Reads and purges stay permissive so that anything
 * already in a log remains fetchable and, more importantly, removable.
 */
private const val RECORD_ID_PATTERN =
    "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"

/**
 * A ceiling on one record version, generous by more than an order of
 * magnitude.
 *
 * The log stores a row per version and puts no limit on versions per record,
 * so this is the blob that decides whether an account can use the server as
 * free storage. The number is argued, not picked: a note at Keep's ~20k
 * character limit is ~43 KB of document JSON
 * (`doc/adr/0011-one-snapshot-per-note.md`), and the `aead-1` envelope adds
 * base64url's ~4/3 expansion on top, so the largest legitimate note lands
 * near 60 KB. The account-scoped records are the other axis -- the labels
 * record carries the whole label set as one map -- and even an implausible
 * thousand labels stays well under this. Attachments would break the
 * estimate, which is exactly why they are not inlined
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
 *
 * A size check and not a format check: the server still never looks inside.
 *
 * `@Size` counts UTF-16 code units rather than bytes. The envelope is JSON
 * wrapping base64url, so it is ASCII and the two coincide -- that is a
 * property of the envelope (`doc/encryption.md`), not of the annotation.
 */
private const val SNAPSHOT_CONTENT_MAX_LENGTH = 1_048_576

/**
 * One whole-note snapshot: metadata and document content together, in a
 * single opaque envelope.
 *
 * [clientChangeId] is the client's own identifier for the queued change, not
 * a server identifier. It is the idempotency key for `(account, id)`, which
 * is what makes a retried push safe. It is a UUID rather than a row counter
 * so it needs no device qualifier -- see
 * `doc/adr/0012-blind-append-only-log.md`.
 */
data class SnapshotDto(
    val clientChangeId: UUID,
    @field:NotBlank
    @field:Pattern(
        regexp = RECORD_ID_PATTERN,
        message = "recordId must be a lowercase v4 UUID",
    )
    val recordId: String,
    @field:NotBlank
    @field:Size(max = SNAPSHOT_CONTENT_MAX_LENGTH)
    val contentJson: String,
)

data class PushRequest(
    val snapshots: List<@Valid SnapshotDto> = emptyList(),
)

/**
 * What the server assigned, and where it put it.
 *
 * [seqByClientChangeId] lets a client recognise its own writes if it has to
 * pull them back. [firstSeq] and [lastSeq] bound the range this push newly
 * occupied, and are **absent from the JSON** when every snapshot was an
 * idempotent replay (the service serializes with `non_null` inclusion). A
 * client must read a missing range as "nothing new was stored", not as zero.
 *
 * A client whose cursor sits at `firstSeq - 1` knows nothing interleaved and
 * may jump straight to [lastSeq] without downloading its own snapshots.
 * That test is only exact because sequence allocation is contiguous.
 */
data class PushResponse(
    val seqByClientChangeId: Map<UUID, Long>,
    val firstSeq: Long?,
    val lastSeq: Long?,
)

/** Opaque to the client; the account's sequence position here. */
data class SyncCursorDto(
    val value: String? = null,
)

data class PullRequest(
    val cursor: SyncCursorDto = SyncCursorDto(),
)

/**
 * A snapshot another device stored.
 *
 * [contentJson] is null exactly when [deleted] is true: a tombstone carries
 * no content, only the fact that this note is gone. Being null, it is
 * omitted from the JSON entirely, so clients should branch on [deleted]
 * rather than on the field being present.
 *
 * [clientChangeId] is handed back rather than kept private because clients
 * name the version an edit was based on by it, and a device can only map
 * that name onto a version it pulled if the pull says which one it is
 * (`doc/adr/0027-fork-detection-and-resolution.md`). It is the same
 * idempotency key the pusher minted, and reading it teaches the server
 * nothing it did not already store.
 */
data class RemoteSnapshotDto(
    val seq: Long,
    val recordId: String,
    val contentJson: String?,
    val deleted: Boolean,
    val clientChangeId: UUID,
)

data class PullResponse(
    val snapshots: List<RemoteSnapshotDto>,
    val nextCursor: SyncCursorDto,
)

/**
 * Versions to drop, identified by sequence alone -- `seq` is unique within
 * an authenticated account, so carrying the note id too would only create
 * requests where the two disagree.
 */
data class PurgeSnapshotsRequest(
    @field:NotEmpty val seqs: List<Long> = emptyList(),
)

data class PurgeResponse(
    val purgedCount: Int,
)

/**
 * Records to fetch by id, bypassing the cursor.
 *
 * The ids are opaque to the server. A client derives or remembers them; that
 * they mean "settings" or "labels" is knowledge this side does not have.
 */
data class FetchRecordsRequest(
    @field:NotEmpty val recordIds: List<String> = emptyList(),
)
