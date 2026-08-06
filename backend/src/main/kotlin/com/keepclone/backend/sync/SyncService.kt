package com.keepclone.backend.sync

import com.keepclone.backend.config.AuthenticatedDevice
import com.keepclone.backend.device.DeviceRepository
import com.keepclone.backend.sync.dto.FetchRecordsRequest
import com.keepclone.backend.sync.dto.PullRequest
import com.keepclone.backend.sync.dto.PullResponse
import com.keepclone.backend.sync.dto.PurgeResponse
import com.keepclone.backend.sync.dto.PurgeSnapshotsRequest
import com.keepclone.backend.sync.dto.PushRequest
import com.keepclone.backend.sync.dto.PushResponse
import com.keepclone.backend.sync.dto.RemoteSnapshotDto
import com.keepclone.backend.sync.dto.SyncCursorDto
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.time.Instant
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
    private val changeLog: ChangeLogStore,
    private val devices: DeviceRepository,
    private val syncProperties: SyncProperties,
    private val deviceProperties: DeviceProperties,
) {

    /**
     * Stores a batch, assigning each new snapshot a sequence.
     *
     * A replayed push stores nothing new and consumes no sequence: the
     * existing row's sequence is looked up and returned unchanged, so a
     * client that lost an ack can retry verbatim. That lookup happens before
     * allocation precisely so a retry does not leave a hole.
     */
    @Transactional
    fun push(caller: AuthenticatedDevice, request: PushRequest): PushResponse {
        changeLog.lockAccount(caller.accountId)

        val seqByClientChangeId = mutableMapOf<UUID, Long>()
        val allocated = mutableListOf<Long>()

        for (snapshot in request.snapshots) {
            val existing = changeLog.findSeq(caller.accountId, snapshot.clientChangeId)
            if (existing != null) {
                seqByClientChangeId[snapshot.clientChangeId] = existing
                continue
            }

            val seq = changeLog.nextSeq(caller.accountId)
            val stored = changeLog.appendSnapshot(
                accountId = caller.accountId,
                seq = seq,
                recordId = snapshot.recordId,
                contentJson = snapshot.contentJson,
                clientChangeId = snapshot.clientChangeId,
            ) ?: changeLog.findSeq(caller.accountId, snapshot.clientChangeId)

            if (stored != null) {
                seqByClientChangeId[snapshot.clientChangeId] = stored
                if (stored == seq) allocated += seq
            }
        }

        touchDevice(caller)

        return PushResponse(
            seqByClientChangeId = seqByClientChangeId,
            firstSeq = allocated.minOrNull(),
            lastSeq = allocated.maxOrNull(),
        )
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
        val highWaterMark = changeLog.maxSeq(caller.accountId)
        val rows = changeLog.snapshotsAfter(caller.accountId, cursor, pageSize)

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

        recordPullPosition(caller, nextCursor)

        return PullResponse(
            snapshots = rows.map {
                RemoteSnapshotDto(
                    seq = it.seq,
                    recordId = it.recordId,
                    contentJson = it.contentJson,
                    deleted = it.deleted,
                )
            },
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
        changeLog.lockAccount(caller.accountId)

        val removed = changeLog.deleteRecordVersions(caller.accountId, recordId)
        if (removed == 0) return PurgeResponse(purgedCount = 0)

        changeLog.replaceTombstone(
            accountId = caller.accountId,
            seq = changeLog.nextSeq(caller.accountId),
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
        val rows = changeLog.latestByRecordIds(caller.accountId, request.recordIds)
        return PullResponse(
            snapshots = rows.map {
                RemoteSnapshotDto(
                    seq = it.seq,
                    recordId = it.recordId,
                    contentJson = it.contentJson,
                    deleted = it.deleted,
                )
            },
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
        changeLog.lockAccount(caller.accountId)
        return PurgeResponse(
            purgedCount = changeLog.purgeSnapshots(caller.accountId, request.seqs),
        )
    }

    /**
     * Removes tombstones every device on the account has already pulled.
     *
     * A device that stops reporting would otherwise pin them forever, which
     * is why an inactive device is signed out first.
     */
    @Transactional
    fun collectTombstones(accountId: UUID): Int {
        changeLog.lockAccount(accountId)
        val cursors = devices.findAllByAccountId(accountId).map { it.lastPulledSeq }
        if (cursors.isEmpty()) return 0
        return changeLog.purgeDeliveredTombstones(accountId, cursors.min())
    }

    /**
     * Signs out devices silent past the threshold.
     *
     * On its next launch such a device re-authenticates and bootstraps from
     * scratch, which is also the moment its stale queued edits are reconciled
     * against what still exists.
     */
    @Transactional
    fun signOutInactiveDevices(): List<UUID> {
        val cutoff = Instant.now().minus(deviceProperties.inactiveAfter)
        val stale = devices.findAllByLastSeenAtBefore(cutoff)
        devices.deleteAll(stale)
        return stale.map { it.accountId }.distinct()
    }

    /** Advances this device's cursor, and its liveness, in one write. */
    private fun recordPullPosition(caller: AuthenticatedDevice, cursor: Long) {
        val device = devices.findById(caller.deviceRowId).orElse(null) ?: return
        val now = Instant.now()
        val staleLiveness =
            device.lastSeenAt.plus(deviceProperties.lastSeenRefreshInterval).isBefore(now)

        if (device.lastPulledSeq == cursor && !staleLiveness) return

        device.lastPulledSeq = cursor
        if (staleLiveness) device.lastSeenAt = now
        devices.save(device)
    }

    /**
     * Refreshes `last_seen_at`, but only once the recorded value is stale
     * enough to be worth a write -- the client polls every five seconds and
     * nothing needs that resolution.
     */
    private fun touchDevice(caller: AuthenticatedDevice) {
        val device = devices.findById(caller.deviceRowId).orElse(null) ?: return
        val now = Instant.now()
        if (device.lastSeenAt.plus(deviceProperties.lastSeenRefreshInterval).isBefore(now)) {
            device.lastSeenAt = now
            devices.save(device)
        }
    }
}
