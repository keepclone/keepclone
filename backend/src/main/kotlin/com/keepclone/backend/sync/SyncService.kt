package com.keepclone.backend.sync

import com.keepclone.backend.account.ACCOUNT_FULL
import com.keepclone.backend.account.StorageCeiling
import com.keepclone.backend.account.StorageFigures
import com.keepclone.backend.auth.AuthenticatedDevice
import com.keepclone.backend.auth.DeviceDirectory
import com.keepclone.backend.sync.dto.CUTS_HISTORY_UNEXPECTED
import com.keepclone.backend.sync.dto.FetchRecordsRequest
import com.keepclone.backend.sync.dto.KIND_CHECKPOINT
import com.keepclone.backend.sync.dto.KIND_DELTA
import com.keepclone.backend.sync.dto.PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT
import com.keepclone.backend.sync.dto.PULLED_THROUGH_SEQ_MISSING
import com.keepclone.backend.sync.dto.PULLED_THROUGH_SEQ_OUT_OF_RANGE
import com.keepclone.backend.sync.dto.PULLED_THROUGH_SEQ_UNEXPECTED
import com.keepclone.backend.sync.dto.PullRequest
import com.keepclone.backend.sync.dto.PullResponse
import com.keepclone.backend.sync.dto.PurgeResponse
import com.keepclone.backend.sync.dto.PurgeSnapshotsRequest
import com.keepclone.backend.sync.dto.PushRequest
import com.keepclone.backend.sync.dto.PushResponse
import com.keepclone.backend.sync.dto.RECORD_DELETED
import com.keepclone.backend.sync.dto.RECORD_GROUP_REFUSED
import com.keepclone.backend.sync.dto.RECORD_ID_MALFORMED
import com.keepclone.backend.sync.dto.RECORD_ID_PATTERN
import com.keepclone.backend.sync.dto.RecordStorageDto
import com.keepclone.backend.sync.dto.RejectedSnapshotDto
import com.keepclone.backend.sync.dto.RemoteSnapshotDto
import com.keepclone.backend.sync.dto.SNAPSHOT_CONTENT_BLANK
import com.keepclone.backend.sync.dto.SNAPSHOT_CONTENT_MAX_LENGTH
import com.keepclone.backend.sync.dto.SNAPSHOT_CONTENT_TOO_LARGE
import com.keepclone.backend.sync.dto.SNAPSHOT_KIND_INVALID
import com.keepclone.backend.sync.dto.SnapshotDto
import com.keepclone.backend.sync.dto.SyncCursorDto
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/**
 * A record's delete refused because the record holds a live row above the
 * `applied_seq` it named: a change its device never applied.
 */
class RecordChangedException : RuntimeException("record changed")

/**
 * A record's delete whose `applied_seq` is missing, not a number, or
 * negative.
 */
class AppliedSeqInvalidException : RuntimeException("applied_seq invalid")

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
    private val savepoints: Savepoints,
) {

    /**
     * Stores a batch, assigning each new snapshot a sequence, names what it
     * refused, and compacts every record it stored a checkpoint of.
     *
     * **A push is atomic per record, not per request**
     * (`doc/adr/0028-outbox-gate.md`). A record with any invalid snapshot in
     * the batch is refused whole -- including its snapshots that would pass
     * on their own, so a record's rows are never half stored -- while every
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
     * allocation precisely so a retry does not leave a hole. A replayed
     * checkpoint compacts nothing either: compaction follows a checkpoint
     * this push stored, and its `pulled_through_seq` exists only for the
     * push that carries it -- it is never written down.
     *
     * A record is refused when storing it would carry the account past its
     * storage limit, under the lock taken below
     * (`doc/adr/0035-an-accounts-storage-is-bounded.md`). A group carrying
     * a new checkpoint is charged what it adds net of what its compaction
     * frees ([chargeFor]), so a checkpoint that shrinks a full account is a
     * way out and is never refused.
     *
     * A record the account holds a tombstone for is refused whole as
     * [RECORD_DELETED], under the same lock, so a push racing a purge is
     * either stored before the tombstone and deleted by it or refused after
     * it. Storing it would put rows under an id the account deleted, which
     * every sibling would import, while the ack left the writer owing
     * nothing when the tombstone reached it -- the edit lost without a word
     * (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). A tombstone
     * already collected refuses nothing.
     */
    @Transactional
    fun push(caller: AuthenticatedDevice, request: PushRequest): PushResponse {
        snapshots.lockAccount(caller.accountId)

        val refused = refusedRecords(caller.accountId, request)
        val seqByClientChangeId = mutableMapOf<UUID, Long>()
        val allocated = mutableListOf<Long>()
        val checkpointed = mutableListOf<SnapshotDto>()

        for (snapshot in request.snapshots) {
            if (refused.containsKey(snapshot.recordId)) continue
            val stored = store(caller.accountId, snapshot) ?: continue
            seqByClientChangeId[snapshot.clientChangeId] = stored.seq
            if (!stored.wasAllocated) continue
            allocated += stored.seq
            if (snapshot.kind == KIND_CHECKPOINT) checkpointed += snapshot
        }
        compact(caller.accountId, checkpointed)

        return PushResponse(
            seqByClientChangeId = seqByClientChangeId,
            firstSeq = allocated.minOrNull(),
            lastSeq = allocated.maxOrNull(),
            rejected = refused.values.flatten(),
        )
    }

    /**
     * Deletes, for each checkpoint this push stored, its record's deltas up
     * to the checkpoint's `pulled_through_seq` and all but the newest
     * checkpoints, in the push's own transaction.
     *
     * Here rather than in the daily maintenance pass because what a pull
     * answers -- the newest checkpoint and the deltas still stored -- is
     * then complete in the same commit that made the checkpoint visible, and
     * storage does not grow between passes. The position is read from the
     * request and dropped with it.
     *
     * A checkpoint that says `cuts_history` is kept alone, which is the
     * whole of what the flag does on this side: the checkpoints retained
     * beside it are history of a record whose writer has just declared it
     * has none, so there is nothing left for them to hold. Expressed as a
     * depth of one rather than a second statement, so a cut and an ordinary
     * push delete by the same rule and only the number differs. Like the
     * position, the flag is read from the request and dropped with it -- a
     * stored one would tell a dump which records had dropped a history, and
     * the server stores no such fact (ADR-0012).
     */
    private fun compact(accountId: UUID, checkpoints: List<SnapshotDto>) {
        for (checkpoint in checkpoints) {
            snapshots.compact(
                accountId = accountId,
                recordId = checkpoint.recordId,
                pulledThroughSeq = checkNotNull(checkpoint.pulledThroughSeq),
                checkpointsKept = checkpointsKeptFor(checkpoint),
            )
        }
    }

    /** One for a checkpoint that cuts, the configured depth otherwise. */
    private fun checkpointsKeptFor(checkpoint: SnapshotDto): Int =
        if (checkpoint.cutsHistory) 1 else syncProperties.checkpointsKept

    /**
     * The records this request may not store, each with every one of its
     * snapshots named.
     *
     * Grouping is by `record_id` rather than per snapshot because a batch can
     * carry several rows of one record, and storing a later delta while
     * refusing the one it follows would leave a sibling importing a change
     * whose predecessor never arrives. Every snapshot of a refused record is
     * named so the client can hold exactly those rows.
     *
     * **Shape first, then the tombstone, then the checkpoint's position,
     * room last.** A malformed or oversized snapshot is one the server will
     * never accept, and a client has to hear that rather than "the account
     * is full", which it would wait out forever. A record the account holds
     * a tombstone for is refused [RECORD_DELETED] before its position and
     * its room are asked about: its writer pulls, and the tombstone ends
     * the record there, so it is never charged against the room nor told
     * to wait for any.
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
        val lastSeq = snapshots.maxSeq(accountId)
        var acceptedBytes = 0L
        val groups = request.snapshots.groupBy(SnapshotDto::recordId)
        val tombstoned = snapshots.tombstonedRecordIds(accountId, groups.keys)
        for ((recordId, group) in groups) {
            val refusal = group.shapeRefusal(lastSeq)
                ?: group.deletedRefusal(recordId in tombstoned)
                ?: positionRefusal(accountId, recordId, group)
            if (refusal != null) {
                refused[recordId] = refusal
                continue
            }
            val charge = chargeFor(accountId, recordId, group, acceptedBytes)
            if (charge == null) {
                refused[recordId] = group.refusedAll(ACCOUNT_FULL)
            } else {
                acceptedBytes += charge
            }
        }
        return refused
    }

    /**
     * Every snapshot of [group] refused when a checkpoint in it has not
     * pulled through its record's newest stored checkpoint; null otherwise.
     *
     * The rule that keeps deletion safe. Pull answers a record with its
     * newest checkpoint and the deltas still stored, and compaction has
     * already deleted the deltas an older checkpoint held. A checkpoint
     * whose writer never pulled that older one does not hold them either,
     * so storing it as the newest would lose them for every device that
     * reads the record afresh. Its writer pulls and tries again.
     *
     * Only for a checkpoint not stored yet: a replay is acknowledged as it
     * stands, whatever landed after it.
     */
    private fun positionRefusal(
        accountId: UUID,
        recordId: String,
        group: List<SnapshotDto>,
    ): List<RejectedSnapshotDto>? {
        val newest = snapshots.newestCheckpointSeq(accountId, recordId)
            ?: return null
        val behind = group.filter {
            it.kind == KIND_CHECKPOINT &&
                checkNotNull(it.pulledThroughSeq) < newest &&
                snapshots.findSeq(accountId, it.clientChangeId) == null
        }
        if (behind.isEmpty()) return null
        return group.map {
            if (it in behind) {
                it.refusal(
                    PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT,
                    "pulledThroughSeq",
                )
            } else {
                it.refusal(RECORD_GROUP_REFUSED, field = null)
            }
        }
    }

    /**
     * What [group] is charged against the account's room, or null when it
     * does not fit behind the [acceptedBytes] this push already took.
     *
     * A group that fits on what it adds is charged that. One that does not,
     * but carries a checkpoint, is measured instead: stored and compacted
     * inside a savepoint, the record's bytes read before and after, and
     * rolled back. What the account would hold after the push is the
     * figure, so a checkpoint whose compaction frees at least what it adds
     * is charged nothing and stored however full the account is -- it is a
     * way out, which the ceiling never refuses (ADR-0035 §4). Measured by
     * running the same statements the push will run, under the lock it
     * already holds, so a replay or a concurrent push cannot make the
     * estimate and the write disagree. Only on a full account, so an
     * ordinary push never stores twice.
     */
    private fun chargeFor(
        accountId: UUID,
        recordId: String,
        group: List<SnapshotDto>,
        acceptedBytes: Long,
    ): Long? {
        val bytes = bytesAdded(accountId, group)
        if (ceiling.roomFor(accountId, acceptedBytes + bytes)) return bytes
        if (group.none { it.kind == KIND_CHECKPOINT }) return null
        val growth = growthAfterCompaction(accountId, recordId, group)
        if (growth <= 0) return 0
        return growth.takeIf { ceiling.roomFor(accountId, acceptedBytes + it) }
    }

    /**
     * How many bytes [recordId] would hold more after storing [group] and
     * compacting behind it -- negative when compaction frees more -- with
     * nothing of it kept.
     */
    private fun growthAfterCompaction(
        accountId: UUID,
        recordId: String,
        group: List<SnapshotDto>,
    ): Long = savepoints.undone {
        val before = recordBytes(accountId, recordId)
        storeAndCompact(accountId, group)
        recordBytes(accountId, recordId) - before
    }

    private fun storeAndCompact(accountId: UUID, group: List<SnapshotDto>) {
        val checkpointed = group.filter {
            store(accountId, it)?.wasAllocated == true &&
                it.kind == KIND_CHECKPOINT
        }
        compact(accountId, checkpointed)
    }

    private fun recordBytes(accountId: UUID, recordId: String): Long =
        snapshots
            .storageFiguresByRecordId(accountId, listOf(recordId))[recordId]
            ?.bytes ?: 0

    /**
     * What storing [group] would add to the account's figure.
     *
     * A snapshot already stored adds nothing, so it is not counted: a
     * replay after a lost ack is already in the figure, and counting it
     * again would refuse the pusher's own retry and leave the client holding
     * rows that are stored (ADR-0035 r4). By change id, so a batch that was
     * only partly stored is charged for the part that was not.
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
        val stored = snapshots.appendSnapshot(accountId, seq, snapshot.toRow())
            ?: snapshots.findSeq(accountId, snapshot.clientChangeId)
            ?: return null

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
     * The cursor returned never passes a row this call did not deliver,
     * except a checkpoint a later checkpoint of its record supersedes: that
     * one is left out on purpose, and the later one is past the cursor too.
     * Otherwise it may lag the log, never lead it: whatever sits above it is
     * still waiting, and since a cursor only moves forward, leading it once
     * would lose that change for good.
     *
     * A cursor above the log's end never reaches here: the controller
     * refuses it first, as a log restored from an older backup
     * (`LogIdentityCheck`). Answered here, it would be written as the
     * device's position, which never comes down, and tombstones the device
     * has not read would be collected past it.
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
     * is gone -- unless the record holds a live row above [appliedSeq], the
     * newest row of it the deleting device had applied.
     *
     * **A delete is the one write refused over a newer row.** Every other
     * write merges, so a stale one converges; a delete merges nothing and
     * destroys every row, so a stale one would destroy a change its device
     * never saw -- a restore another device pushed between that device's last
     * pull and this call. Such a delete throws [RecordChangedException] and
     * drops nothing; the device fetches the record back. The check compares
     * sequence numbers the log already holds and reads no content
     * (`doc/adr/0001-server-never-reads-note-content.md`), under the account
     * lock, so a push either lands before it and refuses the delete or after
     * it and is refused `record_deleted`. A tombstone is no newer row: a
     * retried delete finds nothing live and answers 0, consuming no
     * sequence. [appliedSeq] is compared and dropped -- stored nowhere and
     * logged nowhere, since kept it would record how far behind each device
     * was (`doc/adr/0012-blind-append-only-log.md`).
     *
     * Both halves happen in one transaction, so a client that dies mid-call
     * cannot leave a record half-deleted. The storage ceiling is never asked:
     * a delete is a way out (`doc/adr/0035-an-accounts-storage-is-bounded.md`).
     */
    @Transactional
    fun purgeRecord(
        caller: AuthenticatedDevice,
        recordId: String,
        appliedSeq: Long,
    ): PurgeResponse {
        snapshots.lockAccount(caller.accountId)

        val accountId = caller.accountId
        if (snapshots.holdsLiveRowAbove(accountId, recordId, appliedSeq)) {
            throw RecordChangedException()
        }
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
     * can render anything. Each record comes back as its newest checkpoint
     * and the deltas still stored, in log order, which is what rebuilds it;
     * the older checkpoints kept beside the newest are history and are not
     * sent.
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
        val rows = snapshots.currentByRecordIds(accountId, request.recordIds)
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
private fun List<SnapshotDto>.shapeRefusal(
    lastSeq: Long,
): List<RejectedSnapshotDto>? {
    val faults = map { it to it.fault(lastSeq) }
    if (faults.none { (_, fault) -> fault != null }) return null
    return faults.map { (row, fault) ->
        fault ?: row.refusal(RECORD_GROUP_REFUSED, field = null)
    }
}

/**
 * Every snapshot of a group refused as [RECORD_DELETED] when its record
 * holds a tombstone; null otherwise. A replay is refused with the rest: the
 * purge deleted the row it would find, so it is an edit of a deleted record
 * like any other.
 */
private fun List<SnapshotDto>.deletedRefusal(
    tombstoned: Boolean,
): List<RejectedSnapshotDto>? =
    if (tombstoned) refusedAll(RECORD_DELETED) else null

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
 * Every rule is about shape, never about content: an id that is not a
 * lowercase v4 UUID (`doc/adr/0018-records-on-the-wire.md`), an envelope
 * past the ceiling (`doc/adr/0012-blind-append-only-log.md`), and a `kind`
 * and position that do not agree ([positionFault]). Measuring a string is
 * the furthest this server may go into one -- anything that reads *inside*
 * `contentJson` belongs on the client, whatever it would buy.
 *
 * Checked here rather than by bean validation at the binding edge, because
 * `@Valid` can only refuse the whole request and this has to refuse one
 * record and store the rest (`doc/adr/0028-outbox-gate.md`).
 */
private fun SnapshotDto.fault(lastSeq: Long): RejectedSnapshotDto? =
    envelopeFault() ?: positionFault(lastSeq) ?: cutFault()

private fun SnapshotDto.envelopeFault(): RejectedSnapshotDto? = when {
    !recordIdShape.matches(recordId) -> refusal(RECORD_ID_MALFORMED, "recordId")
    contentJson.isBlank() -> refusal(SNAPSHOT_CONTENT_BLANK, "contentJson")
    contentJson.length > SNAPSHOT_CONTENT_MAX_LENGTH ->
        refusal(SNAPSHOT_CONTENT_TOO_LARGE, "contentJson")
    else -> null
}

/**
 * What is wrong with this row's `kind` and position, given the account's
 * last sequence before this push.
 *
 * A position above [lastSeq] is refused because compaction trusts it: a
 * checkpoint claiming rows that did not exist when it was taken would
 * delete deltas pushed after it that it does not contain. The controller
 * refuses such a push whole before it gets here, as a log restored from an
 * older backup (`LogIdentityCheck`), so what this still answers is a
 * negative position. A replayed checkpoint passes: within one log the
 * account's last sequence only grows, and a restore is what makes it fall.
 */
private fun SnapshotDto.positionFault(lastSeq: Long): RejectedSnapshotDto? =
    when (kind) {
        KIND_DELTA -> pulledThroughSeq?.let {
            refusal(PULLED_THROUGH_SEQ_UNEXPECTED, "pulledThroughSeq")
        }
        KIND_CHECKPOINT -> when (pulledThroughSeq) {
            null -> refusal(PULLED_THROUGH_SEQ_MISSING, "pulledThroughSeq")
            !in 0..lastSeq ->
                refusal(PULLED_THROUGH_SEQ_OUT_OF_RANGE, "pulledThroughSeq")
            else -> null
        }
        else -> refusal(SNAPSHOT_KIND_INVALID, "kind")
    }

/**
 * A delta claiming to cut history, or null when nothing is wrong.
 *
 * Reached only once [positionFault] has found `kind` valid, so the claim is
 * either a checkpoint's -- where it is the whole point -- or a delta's, which
 * is refused rather than ignored: a client that believed it had cut would
 * leave the history it meant to drop on the server for good.
 */
private fun SnapshotDto.cutFault(): RejectedSnapshotDto? =
    if (cutsHistory && kind == KIND_DELTA) {
        refusal(CUTS_HISTORY_UNEXPECTED, "cutsHistory")
    } else {
        null
    }

/** Only called once [fault] found nothing, so `kind` is known to be set. */
private fun SnapshotDto.toRow() = NewSnapshot(
    recordId = recordId,
    contentJson = contentJson,
    clientChangeId = clientChangeId,
    kind = checkNotNull(kind),
)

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
    kind = kind,
)
