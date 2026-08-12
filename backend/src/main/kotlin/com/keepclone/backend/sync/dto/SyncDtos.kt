package com.keepclone.backend.sync.dto

import jakarta.validation.constraints.NotEmpty
import java.util.UUID

/**
 * The shape every record id has on the wire: a lowercase version-4 UUID.
 *
 * Checked in `SyncService.push` rather than by `@Pattern` here, because a
 * push is now refused per record instead of per request
 * (`doc/adr/0028-outbox-gate.md`): bean validation cannot reject one group
 * and store the others. The rule and its reasoning stay at the wire shape
 * they describe, which is why the constant lives here and the service
 * imports it.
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
const val RECORD_ID_PATTERN =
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
 * Measured in UTF-16 code units rather than bytes. The envelope is JSON
 * wrapping base64url, so it is ASCII and the two coincide -- that is a
 * property of the envelope (`doc/encryption.md`), not of how it is counted.
 */
const val SNAPSHOT_CONTENT_MAX_LENGTH = 1_048_576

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
    val recordId: String,
    val contentJson: String,
)

data class PushRequest(
    val snapshots: List<SnapshotDto> = emptyList(),
)

/**
 * Why a snapshot was refused.
 *
 * Codes rather than prose, because the client keeps one on the held row and
 * shows it in a bug report: a message that varied with wording would be an
 * error type nothing could match on
 * (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9).
 */
const val RECORD_ID_MALFORMED = "record_id_malformed"
const val SNAPSHOT_CONTENT_BLANK = "content_blank"
const val SNAPSHOT_CONTENT_TOO_LARGE = "content_too_large"

/**
 * The reason carried by a snapshot that is valid on its own and was refused
 * because another version of the same record was not.
 */
const val RECORD_GROUP_REFUSED = "record_group_refused"

/**
 * One snapshot the server refused, named so the client can hold its row.
 *
 * [field] is the DTO field that failed, or null for a snapshot that is fine
 * on its own and went down with its record's group -- a push is atomic per
 * record, so a version chain is never half stored
 * (`doc/adr/0028-outbox-gate.md`). [reason] is a stable code rather than
 * prose: the client stores it on the held row and shows it in a report, and
 * a message that varied would be an error type nothing could match on.
 */
data class RejectedSnapshotDto(
    val clientChangeId: UUID,
    val field: String?,
    val reason: String,
)

/**
 * What the server assigned, where it put it, and what it refused.
 *
 * [seqByClientChangeId] lets a client recognise its own writes if it has to
 * pull them back. [firstSeq] and [lastSeq] bound the range this push newly
 * occupied, and are **absent from the JSON** when every snapshot was an
 * idempotent replay (the service serializes with `non_null` inclusion). A
 * client must read a missing range as "nothing new was stored", not as zero.
 *
 * A client whose cursor sits at `firstSeq - 1` knows nothing interleaved and
 * may jump straight to [lastSeq] without downloading its own snapshots.
 * That test is only exact because sequence allocation is contiguous, which
 * a partial rejection does not disturb: the stored groups still occupy one
 * range allocated under the account lock.
 *
 * [rejected] names the snapshots that were **not** stored, and the three
 * fields describe the stored groups only. It is why the status is 200 and
 * not 400: part of the request succeeded, and a client that deletes its
 * whole outbox on a 2xx would lose the refused rows
 * (`doc/adr/0028-outbox-gate.md`).
 */
data class PushResponse(
    val seqByClientChangeId: Map<UUID, Long>,
    val firstSeq: Long?,
    val lastSeq: Long?,
    val rejected: List<RejectedSnapshotDto> = emptyList(),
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
