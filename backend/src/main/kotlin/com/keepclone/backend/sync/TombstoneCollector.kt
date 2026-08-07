package com.keepclone.backend.sync

import org.springframework.stereotype.Service

/**
 * Drops tombstones every device on an account has already pulled, across
 * every account that has one.
 *
 * The candidate list comes from the change log, not from the accounts table:
 * an account with no tombstone has nothing to collect, and there is no reason
 * for this pass to know how many accounts exist. That is also why nothing
 * here reaches into `account/`.
 */
@Service
class TombstoneCollector(
    private val syncService: SyncService,
    private val snapshots: SnapshotsRepository,
    private val properties: SyncProperties,
) {

    /** @return how many tombstones were dropped. */
    fun collectEverywhere(): Int {
        val batchSize = properties.maintenanceBatchSize
        var page = snapshots.accountsWithTombstonesAfter(null, batchSize)
        var collected = 0

        while (page.isNotEmpty()) {
            // Per account, because collecting takes that account's advisory
            // lock: one transaction spanning the whole server would hold
            // every one of them at once.
            page.forEach { collected += syncService.collectTombstones(it) }
            page = snapshots.accountsWithTombstonesAfter(page.last(), batchSize)
        }
        return collected
    }
}
