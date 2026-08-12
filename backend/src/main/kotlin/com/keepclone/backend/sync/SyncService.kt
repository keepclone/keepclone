package com.keepclone.backend.sync

import com.keepclone.backend.auth.AuthenticatedDevice
import com.keepclone.backend.sync.dto.FetchRecordsRequest
import com.keepclone.backend.sync.dto.PullRequest
import com.keepclone.backend.sync.dto.PullResponse
import com.keepclone.backend.sync.dto.PurgeResponse
import com.keepclone.backend.sync.dto.PurgeSnapshotsRequest
import com.keepclone.backend.sync.dto.PushRequest
import com.keepclone.backend.sync.dto.PushResponse
import com.keepclone.backend.sync.dto.RECORD_GROUP_REFUSED
import com.keepclone.backend.sync.dto.RECORD_ID_MALFORMED
import com.keepclone.backend.sync.dto.RECORD_ID_PATTERN
import com.keepclone.backend.sync.dto.RejectedSnapshotDto
import com.keepclone.backend.sync.dto.RemoteSnapshotDto
import com.keepclone.backend.sync.dto.SNAPSHOT_CONTENT_BLANK
import com.keepclone.backend.sync.dto.SNAPSHOT_CONTENT_MAX_LENGTH
import com.keepclone.backend.sync.dto.SNAPSHOT_CONTENT_TOO_LARGE
import com.keepclone.backend.sync.dto.SnapshotDto
import com.keepclone.backend.sync.dto.SyncCursorDto
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/**
 * Stores pushed snapshots and hands back what other devices have pushed.
 *
 * It never parses `content_json`: the server's contribution is durability, a
 * total order per account, and isolation, while deciding what a change
 * *means* stays with the clients. That is the property that lets content be
 * encrypted later without the server noticing.
 */
@Service
class SyncService(
    private val snapshots: SnapshotsRepository,
    private val deviceCursors: DeviceCursorsRepository,
    private val syncProperties: SyncProperties,
) {

    /**
     * Stores a batch, assigning each new snapshot a sequence, and names what
     * it refused.
     *
     * **A push is atomic per record, not per request**
     * (`doc/adr/0028-outbox-gate.md`). A record with any invalid snapshot in
     * the batch is refused whole -- including its snapshots that would pass
     * on their own, so a version chain is never half stored -- while every
     * other record is stored and the answer stays a 200. Refusing the whole
     * request instead would let one snapshot the server will never accept
     * block every other record's delivery for as long as the client kept
     * retrying.
     *
     * Sequences follow request order exactly: the batch is walked once, in
     * the order it arrived, and refused records are stepped over rather than
     * gathered. Order is what carries causality into the log
     * (`doc/adr/0012-blind-append-only-log.md`).
     *
     * A replayed push stores nothing new and consumes no sequence: the
     * existing row's sequence is looked up and returned unchanged, so a
     * client that lost an ack can retry verbatim. That lookup happens before
     * allocation precisely so a retry does not leave a hole.
     */
    @Transactional
    fun push(caller: AuthenticatedDevice, request: PushRequest): PushResponse {
        snapshots.lockAccount(caller.accountId)

        val refused = refusedRecords(request.snapshots)
        val seqByClientChangeId = mutableMapOf<UUID, Long>()
        val allocated = mutableListOf<Long>()

        for (snapshot in request.snapshots) {
            if (refused.containsKey(snapshot.recordId)) continue
            val stored = store(caller.accountId, snapshot) ?: continue
            seqByClientChangeId[snapshot.clientChangeId] = stored.seq
            if (stored.wasAllocated) allocated += stored.seq
        }

        return PushResponse(
            seqByClientChangeId = seqByClientChangeId,
            firstSeq = allocated.minOrNull(),
            lastSeq = allocated.maxOrNull(),
            rejected = refused.values.flatten(),
        )
    }

    /**
     * The records this request may not store, each with every one of its
     * snapshots named.
     *
     * Grouping is by `record_id` rather than per snapshot because a batch can
     * carry several versions of one record: storing v3 while refusing v2
     * would leave a sibling pulling a version whose parent does not exist,
     * which fork detection reads as an anomaly
     * (`doc/adr/0027-fork-detection-and-resolution.md`). Every snapshot of a
     * refused record is named so the client can hold exactly those rows.
     */
    private fun refusedRecords(
        batch: List<SnapshotDto>,
    ): Map<String, List<RejectedSnapshotDto>> {
        val refused = linkedMapOf<String, List<RejectedSnapshotDto>>()
        for ((recordId, group) in batch.groupBy(SnapshotDto::recordId)) {
            val faults = group.map { it to it.fault() }
            if (faults.none { (_, fault) -> fault != null }) continue
            refused[recordId] = faults.map { (snapshot, fault) ->
                fault ?: snapshot.refusal(RECORD_GROUP_REFUSED, field = null)
            }
        }
        return refused
    }

    /**
     * Stores one snapshot, or finds where a replay of it already sits.
     *
     * Null when the row could be neither stored nor found, which a concurrent
     * push of the same change id could produce and which leaves the snapshot
     * out of the ack entirely -- so the client keeps its row and retries.
     */
    private fun store(accountId: UUID, snapshot: SnapshotDto): StoredSnapshot? {
        val existing = snapshots.findSeq(accountId, snapshot.clientChangeId)
        if (existing != null) return StoredSnapshot(existing, wasAllocated = false)

        val seq = snapshots.nextSeq(accountId)
        val stored = snapshots.appendSnapshot(
            accountId = accountId,
            seq = seq,
            recordId = snapshot.recordId,
            contentJson = snapshot.contentJson,
            clientChangeId = snapshot.clientChangeId,
        ) ?: snapshots.findSeq(accountId, snapshot.clientChangeId) ?: return null

        return StoredSnapshot(stored, wasAllocated = stored == seq)
    }

    /**
     * Returns snapshots after the caller's cursor, including the caller's
     * own.
     *
     * Filtering the caller out server-side would require the log to record
     * which device wrote each row, which it deliberately does not. A client
     * recognises its own writes from the sequences `push` handed back.
     *
     * The cursor returned never passes a row this call did not deliver. It
     * may lag the log, never lead it: whatever sits above it is still
     * waiting, and since a cursor only moves forward, leading it once would
     * lose that change for good.
     */
    @Transactional
    fun pull(caller: AuthenticatedDevice, request: PullRequest): PullResponse {
        val pageSize = syncProperties.pullPageSize
        val cursor = request.cursor.value?.toLongOrNull() ?: 0L

        // Read the mark before the rows, and keep that order. Each statement
        // sees its own snapshot under READ COMMITTED, so a push committing
        // between the two falls on one side or the other: read the mark last
        // and it counts a push the page below does not contain. Read it
        // first and it can only be stale, which is safe -- sequences are
        // allocated under push's advisory lock, so a committed mark of M
        // means every row up to M is already visible to the query below.
        // Taking that lock here would serialise pull against every write for
        // a guarantee this ordering already provides.
        val highWaterMark = snapshots.maxSeq(caller.accountId)
        val rows = snapshots.after(caller.accountId, cursor, pageSize)

        // A full page means more may be waiting, so stop at the last row
        // read. A partial page means the log is drained, so skip to the
        // high-water mark -- otherwise a cursor could never move past
        // sequences whose rows have since been purged.
        val lastDelivered = rows.lastOrNull()?.seq ?: cursor
        val nextCursor = if (rows.size == pageSize) {
            lastDelivered
        } else {
            maxOf(lastDelivered, highWaterMark)
        }

        // Written even when the page came back empty, and even when the
        // cursor did not move: a device's first pull is what creates its row,
        // and until that row exists nothing holds tombstones back for it.
        deviceCursors.recordPullPosition(
            caller.deviceRowId,
            caller.accountId,
            nextCursor,
        )

        return PullResponse(
            snapshots = rows.map { it.toDto() },
            nextCursor = SyncCursorDto(value = nextCursor.toString()),
        )
    }

    /**
     * Purges one record: every version, plus a tombstone so siblings learn it
     * is gone.
     *
     * Both halves happen in one transaction, so a client that dies mid-call
     * cannot leave a record half-deleted. Correctness does not depend on this
     * running at all -- devices converge on a note being trashed through
     * ordinary snapshots, and this only reclaims the storage.
     */
    @Transactional
    fun purgeRecord(caller: AuthenticatedDevice, recordId: String): PurgeResponse {
        snapshots.lockAccount(caller.accountId)

        val removed = snapshots.deleteRecordVersions(caller.accountId, recordId)
        if (removed == 0) return PurgeResponse(purgedCount = 0)

        snapshots.replaceTombstone(
            accountId = caller.accountId,
            seq = snapshots.nextSeq(caller.accountId),
            recordId = recordId,
        )
        return PurgeResponse(purgedCount = removed)
    }

    /**
     * Returns specific records by id, without a cursor scan.
     *
     * Bootstrap needs this: a fresh device derives its settings record id and
     * fetches it directly, rather than decrypting the whole account before it
     * can render anything. Only the newest version of each is returned --
     * nothing here is interested in history.
     */
    @Transactional(readOnly = true)
    fun fetchRecords(
        caller: AuthenticatedDevice,
        request: FetchRecordsRequest,
    ): PullResponse {
        val rows = snapshots.latestByRecordIds(caller.accountId, request.recordIds)
        return PullResponse(
            snapshots = rows.map { it.toDto() },
            nextCursor = SyncCursorDto(value = null),
        )
    }

    /**
     * Drops specific versions, never a record's newest one.
     *
     * Used by history cleanup, by rank rebalancing, and by the client
     * purging the predecessor of a settings or labels record so those keep a
     * single row rather than a history nobody asked for.
     */
    @Transactional
    fun purgeSnapshots(
        caller: AuthenticatedDevice,
        request: PurgeSnapshotsRequest,
    ): PurgeResponse {
        snapshots.lockAccount(caller.accountId)
        return PurgeResponse(
            purgedCount = snapshots.purge(caller.accountId, request.seqs),
        )
    }

    /**
     * Removes tombstones every device on the account has already pulled.
     *
     * An account with no cursors at all collects nothing. That is the
     * fail-safe: a lookup that goes wrong makes this collect *less* rather
     * than more, and a tombstone kept too long costs storage while one
     * dropped too early costs a note that comes back from the dead.
     */
    @Transactional
    fun collectTombstones(accountId: UUID): Int {
        snapshots.lockAccount(accountId)
        val lowest = deviceCursors.lowestCursor(accountId) ?: return 0
        return snapshots.purgeDeliveredTombstones(accountId, lowest)
    }
}

/** Where a snapshot ended up, and whether this push is what put it there. */
private data class StoredSnapshot(val seq: Long, val wasAllocated: Boolean)

private val recordIdShape = Regex(RECORD_ID_PATTERN)

/**
 * What is wrong with this snapshot, or null when nothing is.
 *
 * Both rules are about shape, never about content: an id that is not a
 * lowercase v4 UUID (`doc/adr/0018-records-on-the-wire.md`) and an envelope
 * past the ceiling (`doc/adr/0012-blind-append-only-log.md`). Measuring a
 * string is the furthest this server may go into one -- anything that reads
 * *inside* `contentJson` belongs on the client, whatever it would buy.
 *
 * Checked here rather than by bean validation at the binding edge, because
 * `@Valid` can only refuse the whole request and this has to refuse one
 * record and store the rest (`doc/adr/0028-outbox-gate.md`).
 */
private fun SnapshotDto.fault(): RejectedSnapshotDto? = when {
    !recordIdShape.matches(recordId) -> refusal(RECORD_ID_MALFORMED, "recordId")
    contentJson.isBlank() -> refusal(SNAPSHOT_CONTENT_BLANK, "contentJson")
    contentJson.length > SNAPSHOT_CONTENT_MAX_LENGTH ->
        refusal(SNAPSHOT_CONTENT_TOO_LARGE, "contentJson")
    else -> null
}

private fun SnapshotDto.refusal(reason: String, field: String?) =
    RejectedSnapshotDto(
        clientChangeId = clientChangeId,
        field = field,
        reason = reason,
    )

/**
 * Both read paths answer with the same shape, and that is a contract rather
 * than a coincidence: a client applies a record the same way whether it
 * arrived by cursor scan or by id, so a field present in one answer and
 * missing from the other would make the two disagree.
 */
private fun Snapshot.toDto() = RemoteSnapshotDto(
    seq = seq,
    recordId = recordId,
    contentJson = contentJson,
    deleted = deleted,
    clientChangeId = clientChangeId,
)
