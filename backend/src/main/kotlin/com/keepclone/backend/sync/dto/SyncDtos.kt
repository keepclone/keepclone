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

/**
 * A batch, and per record the version this device believes it is
 * superseding.
 *
 * [expectedSeqByRecordId] is a claim, checked under the same account lock
 * the batch is stored under: the `seq` of the version the pusher thinks is
 * that record's newest, with `0` for "the account has no version of this
 * record yet". Zero is the position before the first sequence -- what
 * `accounts.last_seq` starts at and what an unset pull cursor means -- so a
 * record's first version and its hundredth go through one comparison with no
 * null branch. It closes the gap between a device's pull and its push, in
 * which another device can land a version the pusher would then overwrite
 * without ever having seen it
 * (`doc/adr/0027-fork-detection-and-resolution.md`).
 *
 * The claim is over `seq`, never over the parent named inside the payload:
 * `seq` is the server's own plaintext column, so checking it teaches this
 * side nothing it did not already store
 * (`doc/adr/0001-server-never-reads-note-content.md`).
 *
 * **A key nobody sent is a claim nobody made.** A record absent from the map
 * is unchecked, and a client that sends no map at all pushes exactly as it
 * did before this field existed -- which is what makes it additive and why
 * the API version did not move (`doc/adr/0029-api-version-negotiation.md`).
 *
 * **A coordination mechanism, not a security control.** A client may name
 * any sequence it likes and a large one passes everything, exactly as it may
 * write a payload claiming a parent it never read. A blind server cannot
 * tell the two apart; what this closes is the race between honest devices,
 * not a device that lies (`doc/security.md`).
 */
data class PushRequest(
    val snapshots: List<SnapshotDto> = emptyList(),
    val expectedSeqByRecordId: Map<String, Long> = emptyMap(),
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
 * The reason carried by every snapshot of a record the account moved past
 * the version this push named in [PushRequest.expectedSeqByRecordId].
 *
 * Another device wrote between this one's pull and its push, so the branch
 * is based on a version the account has already left behind. **The one
 * refusal that is not permanent**: the client pulls the winning version,
 * finds the same fork its own gate would have found, and resolves it
 * (`doc/adr/0027-fork-detection-and-resolution.md`).
 */
const val RECORD_VERSION_MOVED = "record_version_moved"

/**
 * One snapshot the server refused, named so the client can hold its row.
 *
 * [field] is the DTO field that failed, and is null whenever no field is at
 * fault: a snapshot that is fine on its own and went down with its record's
 * group -- a push is atomic per record, so a version chain is never half
 * stored (`doc/adr/0028-outbox-gate.md`) -- and a record the account moved
 * on, where what was refused is the whole group's position in the log rather
 * than anything in the bytes. [reason] is a stable code rather than prose:
 * the client stores it on the held row and shows it in a report, and a
 * message that varied would be an error type nothing could match on.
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

/**
 * What one record's stored history costs.
 *
 * [snapshotCount] counts the versions carrying content, which is why a
 * record left holding only a tombstone reads as zero and zero: a tombstone
 * is a fact about the record, not a version of it, and counting it would
 * make the count and the bytes describe different sets.
 *
 * **Snapshots only.** A record's attachments are not in here and no field
 * will put them there -- which blobs a record references is readable only
 * from its encrypted document, so the join belongs to the client
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r4). A client
 * adds the size of each blob a note names, and because an attachment
 * belongs to one note, the notes then add up to the account total on
 * `GET /account/storage`.
 */
data class RecordStorageDto(
    val snapshotCount: Long,
    val contentBytes: Long,
)

/**
 * The answer to both read paths, and to only one of them with figures.
 *
 * [storageByRecordId] is filled by `records:fetch` and left null by `pull`,
 * where `non_null` inclusion drops it from the JSON entirely -- so a pull
 * answers exactly as it did before the field existed, rather than with an
 * empty map a client would have to know to ignore.
 *
 * That asymmetry is the design, not an omission. A pull page holds many
 * versions of one record rather than one of many, so the group-by would
 * land on a call every device makes every five seconds; and echo
 * suppression means a record only this device edits never arrives by pull
 * at all, so the figure that mattered most would be the one that went
 * stale. `records:fetch` names the records it wants, which makes a figure
 * per record metadata about something the caller is already asking for --
 * the way `push` answers with `seq_by_client_change_id`.
 *
 * Its keys are exactly the records [snapshots] carries: both come from the
 * ids the caller named, and a record with a row has a head. The count may
 * sit one version ahead of that head under a concurrent push, since the two
 * statements take their own snapshots -- a figure that is momentarily
 * generous, never one that is wrong about a record.
 */
data class PullResponse(
    val snapshots: List<RemoteSnapshotDto>,
    val nextCursor: SyncCursorDto,
    val storageByRecordId: Map<String, RecordStorageDto>? = null,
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
