package com.keepclone.backend.sync

import com.keepclone.backend.account.AccountRepository
import org.slf4j.LoggerFactory
import org.springframework.scheduling.annotation.Scheduled
import org.springframework.stereotype.Component

/**
 * The housekeeping that keeps tombstones from accumulating forever.
 *
 * A tombstone may only be dropped once every device on its account has
 * pulled past it, so a device that never comes back would pin the whole set
 * indefinitely. Signing such devices out first is what makes the collection
 * terminate -- the two halves belong together and run in that order.
 *
 * Daily is frequent enough: nothing here is required for correctness, only
 * for storage.
 */
@Component
class SyncMaintenance(
    private val syncService: SyncService,
    private val accounts: AccountRepository,
) {

    private val logger = LoggerFactory.getLogger(SyncMaintenance::class.java)

    @Scheduled(cron = "\${keepclone.sync.maintenance-cron:0 0 4 * * *}")
    fun run() {
        val signedOut = syncService.signOutInactiveDevices()
        if (signedOut.isNotEmpty()) {
            logger.info("signed out inactive devices on {} account(s)", signedOut.size)
        }

        var collected = 0
        accounts.findAll().forEach { collected += syncService.collectTombstones(it.id) }
        if (collected > 0) logger.info("collected {} delivered tombstone(s)", collected)
    }
}
