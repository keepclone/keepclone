package com.keepclone.backend.sync.dto

import jakarta.validation.Valid
import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.NotEmpty
import jakarta.validation.constraints.Size
import java.util.UUID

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
    @field:NotBlank @field:Size(max = 64) val recordId: String,
    @field:NotBlank val contentJson: String,
)

data class PushRequest(
    @field:Valid val snapshots: List<SnapshotDto> = emptyList(),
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
 */
data class RemoteSnapshotDto(
    val seq: Long,
    val recordId: String,
    val contentJson: String?,
    val deleted: Boolean,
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
