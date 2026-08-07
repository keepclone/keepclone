package com.keepclone.backend.sync

import org.slf4j.LoggerFactory
import org.springframework.scheduling.annotation.Scheduled
import org.springframework.stereotype.Component

/**
 * The housekeeping that keeps tombstones from accumulating forever.
 *
 * A tombstone may only be dropped once every device on its account has pulled
 * past it, so what this pass really does is make sure the set of cursors it
 * takes the minimum of is the right one -- add the devices that enrolled and
 * went quiet, drop the ones that are gone -- and only then collect.
 *
 * Signing inactive devices out is no longer part of it. That is auth's, and
 * runs on its own schedule shortly before this one
 * (`doc/adr/0025-backend-slices-own-their-tables.md`). The two no longer have
 * to be ordered: a sign-out this pass missed is picked up by the next, and
 * nothing here is required for correctness -- only for storage.
 */
@Component
class SyncMaintenance(
    private val reconciler: DeviceCursorReconciler,
    private val collector: TombstoneCollector,
) {

    private val logger = LoggerFactory.getLogger(SyncMaintenance::class.java)

    @Scheduled(cron = "\${keepclone.sync.maintenance-cron:0 0 4 * * *}")
    fun run() {
        val seeded = reconciler.seedMissingCursors()
        if (seeded > 0) logger.info("seeded {} device cursor(s)", seeded)

        val forgotten = reconciler.forgetRevokedDevices()
        if (forgotten > 0) logger.info("dropped {} orphaned cursor(s)", forgotten)

        val collected = collector.collectEverywhere()
        if (collected > 0) logger.info("collected {} delivered tombstone(s)", collected)
    }
}
