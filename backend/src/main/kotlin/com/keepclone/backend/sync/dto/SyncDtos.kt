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

/** A row that is a document's full state. */
const val KIND_CHECKPOINT = "checkpoint"

/** A row that is a change to a document, since some earlier state. */
const val KIND_DELTA = "delta"

/**
 * One row of a record's history: a checkpoint or a delta, in a single
 * opaque envelope
 * (`doc/adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md`).
 *
 * [clientChangeId] is the client's own identifier for the queued change, not
 * a server identifier. It is the idempotency key for `(account, id)`, which
 * is what makes a retried push safe. It is a UUID rather than a row counter
 * so it needs no device qualifier -- see
 * `doc/adr/0012-blind-append-only-log.md`.
 *
 * [kind] is [KIND_CHECKPOINT] or [KIND_DELTA], stored in plaintext beside
 * the envelope because the server needs it to answer a pull with the newest
 * checkpoint and the deltas after it; what the record *is* stays inside the
 * envelope. [pulledThroughSeq] is set on a checkpoint and on nothing else:
 * the cursor its writer had pulled through, which says which deltas the
 * checkpoint holds. It is used by the push that carries it to delete those
 * deltas and is never stored -- kept, it would be a history of how far
 * behind each writer was, which a dump could read (`doc/security.md`); in
 * transit it says nothing the pull's own cursor did not. Both are nullable
 * here and checked in `SyncService.push`, so a row missing one is refused
 * for its record rather than failing the whole request at the binding edge.
 *
 * [cutsHistory] is a checkpoint's claim that it carries its record's state
 * without the history behind it, so the checkpoints kept beside it hold
 * nothing it lacks and may go. The push that carries it compacts that record
 * to this one checkpoint; like [pulledThroughSeq] it is never stored, and
 * for the same reason. It is a boolean beside [kind] and nothing opens the
 * envelope to check it: what a checkpoint contains is the client's claim,
 * and the server only acts on it
 * (`doc/adr/0001-server-never-reads-note-content.md`). Absent means false,
 * so a row that says nothing says the ordinary thing.
 */
data class SnapshotDto(
    val clientChangeId: UUID,
    val recordId: String,
    val contentJson: String,
    val kind: String? = null,
    val pulledThroughSeq: Long? = null,
    val cutsHistory: Boolean = false,
)

/**
 * A batch of rows, stored in request order.
 *
 * There is no claim about what the pusher last saw. A record's rows are
 * CRDT changes that merge wherever they land, so a write between a device's
 * pull and its push is not a version to refuse over; what a checkpoint
 * contains is said by its own [SnapshotDto.pulledThroughSeq].
 */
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

/** A row whose `kind` is absent or neither `checkpoint` nor `delta`. */
const val SNAPSHOT_KIND_INVALID = "kind_invalid"

/** A checkpoint that does not say how far its writer had pulled. */
const val PULLED_THROUGH_SEQ_MISSING = "pulled_through_seq_missing"

/**
 * A delta carrying a position. Only a checkpoint claims to contain earlier
 * rows; a position on a delta would be a claim nothing reads, and accepting
 * it would let a client believe it had said something.
 */
const val PULLED_THROUGH_SEQ_UNEXPECTED = "pulled_through_seq_unexpected"

/**
 * A checkpoint naming a position below zero or above the account's last
 * sequence before this push. A writer cannot have pulled a row that did not
 * exist yet, and compaction would delete deltas pushed after the checkpoint
 * was taken that it does not hold. A position above the end is found before
 * the push, as a restored log ([LOG_RESTARTED]), so this answers a negative
 * one.
 */
const val PULLED_THROUGH_SEQ_OUT_OF_RANGE = "pulled_through_seq_out_of_range"

/**
 * A checkpoint whose writer had not pulled through its record's newest
 * stored checkpoint. That checkpoint's compaction deleted deltas this one
 * does not hold, so storing it as the newest would lose them. Not
 * permanent: the writer pulls, and its next checkpoint passes.
 */
const val PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT =
    "pulled_through_seq_behind_checkpoint"

/**
 * A row of a record the account holds a tombstone for: another device
 * deleted it for good. Every row of the record carries it and none is at
 * fault. Permanent for the record, not for the edit: its writer pulls, the
 * tombstone ends the record there, and an edit it still owed of a note
 * comes back as a note of its own
 * (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). Stored instead, the
 * edit would be acknowledged, owed by nobody when the tombstone arrived, and
 * lost -- while every sibling imported it under an id the account deleted.
 */
const val RECORD_DELETED = "record_deleted"

/**
 * A delta claiming to cut its record's history. Only a checkpoint carries a
 * record's whole state, so only a checkpoint can stand in for the history
 * behind it; acting on the claim would delete checkpoints holding changes the
 * delta does not have.
 */
const val CUTS_HISTORY_UNEXPECTED = "cuts_history_unexpected"

/**
 * One snapshot the server refused, named so the client can hold its row.
 *
 * [field] is the DTO field that failed, and is null whenever no field is at
 * fault: a snapshot that is fine on its own and went down with its record's
 * group -- a push is atomic per record, so a record's rows are never half
 * stored (`doc/adr/0028-outbox-gate.md`) -- and a record that would not fit
 * the account, where what was refused is the group's cost rather than
 * anything in the bytes. [reason] is a stable code rather than prose:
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
 * A row some device stored, the caller included.
 *
 * [contentJson] is null exactly when [deleted] is true: a tombstone carries
 * no content, only the fact that this record is gone. Being null, it is
 * omitted from the JSON entirely, so clients should branch on [deleted]
 * rather than on the field being present. [kind] is absent on a tombstone
 * for the same reason.
 *
 * [clientChangeId] is handed back so a device can recognise a row of its
 * own whose ack it lost. It is the same idempotency key the pusher minted,
 * and reading it teaches the server nothing it did not already store.
 */
data class RemoteSnapshotDto(
    val seq: Long,
    val recordId: String,
    val contentJson: String?,
    val deleted: Boolean,
    val clientChangeId: UUID,
    val kind: String?,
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
 * ids the caller named, and a record's newest row is never left out, so a
 * record with a row is answered with at least that one. The figures count
 * every stored row, the older checkpoints included -- they are what the
 * record costs, not what the answer sends. They may differ from the rows
 * answered by a concurrent push or compaction, since the two statements take
 * their own snapshots -- a figure that is momentarily off by what that write
 * changed, never one that is wrong about a record.
 */
data class PullResponse(
    val snapshots: List<RemoteSnapshotDto>,
    val nextCursor: SyncCursorDto,
    val storageByRecordId: Map<String, RecordStorageDto>? = null,
    /**
     * The identity of the log the page was read from, on a pull and on
     * nothing else: a device that holds none takes it, and names it on
     * every sync call after (`LOG_ID_HEADER`).
     */
    val logId: String? = null,
)

/**
 * The identity of the log a device has been reading, as a pull answered
 * it; absent until the device holds one
 * (`doc/adr/0045-a-restored-log-is-found-by-its-identity.md`).
 */
const val LOG_ID_HEADER = "Keepclone-Log-Id"

/**
 * The highest position a device has heard in that log -- a pull's next
 * cursor, an ack's `last_seq` -- whatever it has read since. Absent means
 * 0. A number above the account's `last_seq` is a position the log handed
 * out and lost.
 */
const val LOG_SEEN_HEADER = "Keepclone-Log-Seen"

/**
 * A 409 on any sync call: the log the call names is not the account's any
 * more, because the server was restored from an older backup. The body
 * carries `log_id`, the identity to name from now on; the device reads the
 * log again from the start and puts back what it holds. Nothing of the call
 * was carried out.
 */
const val LOG_RESTARTED = "log_restarted"

/** A 400 on any sync call: `Keepclone-Log-Seen` is not a number of at least 0. */
const val LOG_SEEN_INVALID = "log_seen_invalid"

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
 * The query parameter a record's delete names the newest row of the record
 * its device applied with: `DELETE /sync/records/{recordId}?applied_seq=n`.
 * A parameter rather than a body, because a `DELETE`'s body has no meaning
 * in HTTP and a proxy may drop it.
 */
const val APPLIED_SEQ = "applied_seq"

/**
 * A 409 on a record's delete: the record holds a live row above the
 * `applied_seq` the delete named, a change its device never applied --
 * most often a restore another device pushed. Nothing is dropped, and the
 * device fetches the record back (`doc/adr/0018-records-on-the-wire.md`'s
 * revision of 2026-10-07).
 */
const val RECORD_CHANGED = "record_changed"

/**
 * A 400 on a record's delete: `applied_seq` missing, not a number, or
 * negative.
 */
const val APPLIED_SEQ_INVALID = "applied_seq_invalid"

/**
 * Records to fetch by id, bypassing the cursor.
 *
 * The ids are opaque to the server. A client derives or remembers them; that
 * they mean "settings" or "labels" is knowledge this side does not have.
 */
data class FetchRecordsRequest(
    @field:NotEmpty val recordIds: List<String> = emptyList(),
)
