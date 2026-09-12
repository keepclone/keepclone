package com.keepclone.backend.sync

import com.keepclone.backend.account.ACCOUNT_FULL
import com.keepclone.backend.account.StorageCeiling
import com.keepclone.backend.account.StorageFigures
import com.keepclone.backend.auth.AuthenticatedDevice
import com.keepclone.backend.auth.DeviceDirectory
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
import com.keepclone.backend.sync.dto.RECORD_VERSION_MOVED
import com.keepclone.backend.sync.dto.RecordStorageDto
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
    private val devices: DeviceDirectory,
    private val ceiling: StorageCeiling,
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
     *
     * A record is also refused when the account has moved past the version
     * the push named for it
     * (`PushRequest.expectedSeqByRecordId`), which is what closes the gap
     * between a device's pull and its push. The comparison runs under the
     * advisory lock taken above and before anything is stored, so two pushes
     * racing each other cannot both find the record where they left it.
     *
     * And a record is refused when storing it would carry the account past
     * its storage limit, under the same lock
     * (`doc/adr/0035-an-accounts-storage-is-bounded.md`).
     */
    @Transactional
    fun push(caller: AuthenticatedDevice, request: PushRequest): PushResponse {
        snapshots.lockAccount(caller.accountId)

        val refused = refusedRecords(caller.accountId, request)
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
     *
     * **Shape first, expectation second, room last.** A malformed or
     * oversized snapshot is one the server will never accept, and a client
     * has to hear that rather than "try again with a fresher expectation",
     * which it would obey forever. And a record that raced another writer is
     * told so before it is told the account is full: its bytes are about to
     * change when the fork is resolved, and freeing room for them first
     * would be work spent on a version that will not be stored.
     *
     * Room is checked group by group in request order, each against what
     * the account holds plus what this push has already accepted. A group
     * that does not fit takes nothing from the total, so a smaller group
     * behind it may still fit -- a refusal is per record, and one record not
     * fitting says nothing about the next.
     */
    private fun refusedRecords(
        accountId: UUID,
        request: PushRequest,
    ): Map<String, List<RejectedSnapshotDto>> {
        val refused = linkedMapOf<String, List<RejectedSnapshotDto>>()
        var acceptedBytes = 0L
        val groups = request.snapshots.groupBy(SnapshotDto::recordId)
        for ((recordId, group) in groups) {
            val refusal = group.shapeRefusal()
                ?: versionRefusal(accountId, recordId, group, request)
            if (refusal != null) {
                refused[recordId] = refusal
                continue
            }
            val bytes = bytesAdded(accountId, group)
            if (ceiling.roomFor(accountId, acceptedBytes + bytes)) {
                acceptedBytes += bytes
            } else {
                refused[recordId] = group.refusedAll(ACCOUNT_FULL)
            }
        }
        return refused
    }

    /**
     * Every snapshot of [recordId] refused as moved, or null when the push
     * named no expectation for it or the account has not moved past it.
     */
    private fun versionRefusal(
        accountId: UUID,
        recordId: String,
        group: List<SnapshotDto>,
        request: PushRequest,
    ): List<RejectedSnapshotDto>? {
        val expected = request.expectedSeqByRecordId[recordId] ?: return null
        if (!movedPast(accountId, recordId, group, expected)) return null
        return group.refusedAll(RECORD_VERSION_MOVED)
    }

    /**
     * What storing [group] would add to the account's figure.
     *
     * A snapshot already stored adds nothing, so it is not counted: a
     * replay after a lost ack is already in the figure, and counting it
     * again would refuse the pusher's own retry and leave the client holding
     * rows that are stored (ADR-0035 r4). By change id, as [movedPast]
     * excludes them, so a batch that was only partly stored is charged for
     * the part that was not.
     *
     * Measured as UTF-8 octets because that is what `octet_length` stores
     * beside each row, so the figure moves by exactly what was checked. Not
     * `length`, which is what the per-snapshot cap measures: UTF-16 units.
     * The envelope is ASCII and the two coincide today; the choice is about
     * what the number means.
     */
    private fun bytesAdded(accountId: UUID, group: List<SnapshotDto>): Long =
        group
            .filter { snapshots.findSeq(accountId, it.clientChangeId) == null }
            .sumOf { it.contentJson.toByteArray(Charsets.UTF_8).size.toLong() }

    /**
     * Whether another writer has moved [recordId] past [expected] since the
     * pusher last looked.
     *
     * The batch's own changes for the record are excluded, which is what
     * keeps a replay storable: a retry names the same expectation as the
     * push whose ack was lost, and the versions above it are its own.
     */
    private fun movedPast(
        accountId: UUID,
        recordId: String,
        group: List<SnapshotDto>,
        expected: Long,
    ): Boolean = snapshots.hasVersionAbove(
        accountId = accountId,
        recordId = recordId,
        seq = expected,
        exceptClientChangeIds = group.map(SnapshotDto::clientChangeId),
    )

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
     * Returns specific records by id, without a cursor scan, and says what
     * each one's history costs.
     *
     * Bootstrap needs this: a fresh device derives its settings record id and
     * fetches it directly, rather than decrypting the whole account before it
     * can render anything. Only the newest version of each is returned --
     * nothing here is interested in history.
     *
     * The figures are the exception, and they are about the history this
     * call declines to send: how many versions the record holds and what
     * they cost. A caller that names a record is asking about that record,
     * so the number rides on the answer rather than on a second endpoint
     * (`PullResponse.storageByRecordId` says why `pull` carries none). Both
     * statements read the same rows and neither reads content -- the second
     * sums a column Postgres generates from `content_json` without this
     * side ever naming it.
     */
    @Transactional(readOnly = true)
    fun fetchRecords(
        caller: AuthenticatedDevice,
        request: FetchRecordsRequest,
    ): PullResponse {
        val accountId = caller.accountId
        val rows = snapshots.latestByRecordIds(accountId, request.recordIds)
        val figures =
            snapshots.storageFiguresByRecordId(accountId, request.recordIds)
        return PullResponse(
            snapshots = rows.map { it.toDto() },
            nextCursor = SyncCursorDto(value = null),
            storageByRecordId = figures.mapValues { (_, it) -> it.toDto() },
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
     * An account holding no cursor at all is two different states wearing one
     * shape, and they are told apart by asking `auth/` rather than by reading
     * the absence:
     *
     * - **auth has no device either.** Every device is gone, so there is
     *   nobody left to deliver to and every tombstone has been delivered
     *   everywhere it was ever going. They go.
     * - **auth still has a device.** The two sources disagree, which means
     *   this slice's derived state has not caught up -- a device that
     *   enrolled between this pass's seed step and its collect step, or a
     *   sweep that overreached. Then nothing is collected. That is the
     *   fail-safe, and it is attached to the disagreement rather than to the
     *   absence: a lookup that goes wrong must collect *less* rather than
     *   more, because a tombstone kept too long costs storage while one
     *   dropped too early costs a note that comes back from the dead.
     */
    @Transactional
    fun collectTombstones(accountId: UUID): Int {
        snapshots.lockAccount(accountId)
        val lowest = deviceCursors.lowestCursor(accountId)
            ?: return collectFromDevicelessAccount(accountId)
        return snapshots.purgeDeliveredTombstones(accountId, lowest)
    }

    /**
     * Collects on an account whose cursor set is empty, once `auth/` confirms
     * there is no device behind it.
     *
     * Dropping a tombstone is safe here because no device can arrive at such
     * an account except by enrolling, and enrolment already accounts for a
     * tombstone that was collected while it was away: a database bound to
     * nobody has nothing to reconcile, one bound to another account is wiped,
     * and one bound to *this* account rejoins -- forgetting its cursor,
     * re-reading the log from the start, and finding deletions by absence
     * (`doc/adr/0003-opaque-per-device-tokens.md`,
     * `doc/adr/0013-deletion-via-tombstone-and-purge.md`). The account's live
     * snapshots are untouched, which is what `doc/recovery.md` promises
     * someone coming back with the recovery kit.
     */
    private fun collectFromDevicelessAccount(accountId: UUID): Int {
        if (devices.hasDevices(accountId)) return 0
        return snapshots.purgeDeliveredTombstones(
            accountId,
            NO_DEVICE_LEFT_TO_WAIT_FOR,
        )
    }
}

/**
 * The cursor an account with no devices is collected up to.
 *
 * Collection purges every tombstone at or below the *minimum* of the account's
 * cursors, and the minimum over an empty set is +infinity -- every tombstone
 * is below it, because there is no device whose position could be lower. This
 * names that reading rather than reaching for a second delete statement that
 * would say the same thing without saying why.
 */
private const val NO_DEVICE_LEFT_TO_WAIT_FOR = Long.MAX_VALUE

/** Where a snapshot ended up, and whether this push is what put it there. */
private data class StoredSnapshot(val seq: Long, val wasAllocated: Boolean)

private val recordIdShape = Regex(RECORD_ID_PATTERN)

/**
 * Every snapshot of a group refused, each with its own fault or as having
 * gone down with the group; null when none of them is at fault.
 */
private fun List<SnapshotDto>.shapeRefusal(): List<RejectedSnapshotDto>? {
    val faults = map { it to it.fault() }
    if (faults.none { (_, fault) -> fault != null }) return null
    return faults.map { (row, fault) ->
        fault ?: row.refusal(RECORD_GROUP_REFUSED, field = null)
    }
}

/**
 * Every snapshot of a group refused for [reason], which is about where the
 * group would sit or what it would cost and never about one row's bytes --
 * so no field is named.
 */
private fun List<SnapshotDto>.refusedAll(reason: String) =
    map { it.refusal(reason, field = null) }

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
private fun StorageFigures.toDto() = RecordStorageDto(
    snapshotCount = count,
    contentBytes = bytes,
)

private fun Snapshot.toDto() = RemoteSnapshotDto(
    seq = seq,
    recordId = recordId,
    contentJson = contentJson,
    deleted = deleted,
    clientChangeId = clientChangeId,
)
