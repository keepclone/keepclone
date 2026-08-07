package com.keepclone.backend.sync

import com.keepclone.backend.auth.DeviceDirectory
import org.slf4j.LoggerFactory
import org.springframework.stereotype.Service
import java.time.Instant

/**
 * Keeps `sync`'s cursor table in step with the devices `auth` actually holds.
 *
 * Both halves are questions, not notifications. Auth publishes no event when
 * a device enrols or is signed out, and does not know this class exists
 * (`doc/adr/0025-backend-slices-own-their-tables.md`). Neither half is
 * required for correctness in the ordinary case -- the pull path creates a
 * device's cursor itself, and a stray cursor only delays collection -- which
 * is exactly why a self-healing sweep is worth more here than a message that
 * has to be delivered.
 *
 * Every pass is bounded and resumable: it works in pages, each page is one
 * statement, and stopping halfway costs nothing but the work not yet done.
 */
@Service
class DeviceCursorReconciler(
    private val deviceCursors: DeviceCursorsRepository,
    private val devices: DeviceDirectory,
    private val properties: SyncProperties,
) {

    private val logger = LoggerFactory.getLogger(DeviceCursorReconciler::class.java)

    /**
     * Gives a cursor to devices that enrolled and then went quiet.
     *
     * A device that has pulled once already has a row, so in practice this
     * finds nothing. It exists for the device that enrols, pushes, and never
     * pulls: it holds records it created, and without a cursor pinning them,
     * a tombstone for one of those records could be collected before it ever
     * asks -- leaving it with a local copy of a note deleted elsewhere.
     *
     * @return how many cursors were created.
     */
    fun seedMissingCursors(): Int {
        val startedAt = Instant.now()
        val batchSize = properties.maintenanceBatchSize
        var since = deviceCursors.devicesSweptThrough()
            .minus(properties.seedWindowOverlap)
        var seeded = 0

        while (true) {
            val page = devices.enrolledSince(since, batchSize)
            page.forEach { seeded += deviceCursors.seed(it.deviceRowId, it.accountId) }

            if (page.size < batchSize) {
                // The watermark is where the pass *started*, not where it
                // finished, so an enrolment that landed while it ran is
                // caught next time rather than stepped over.
                deviceCursors.recordDevicesSweptThrough(startedAt)
                return seeded
            }

            val oldestUnseen = page.last().enrolledAt
            if (oldestUnseen == since) {
                // A full page all bearing one instant: there is no later
                // point to resume from, so leave the watermark alone and let
                // the next pass retry rather than skip the tail.
                logger.warn(
                    "seeding stalled at {} -- more than {} devices share one enrolment instant",
                    since,
                    batchSize,
                )
                return seeded
            }
            since = oldestUnseen
        }
    }

    /**
     * Drops cursors whose device `auth` no longer has.
     *
     * Pages over this slice's own table and asks `auth` only about the ids on
     * the page, so neither side ever hands the other a list of everything.
     *
     * @return how many cursors were dropped.
     */
    fun forgetRevokedDevices(): Int {
        val batchSize = properties.maintenanceBatchSize
        var after = deviceCursors.deviceIdsAfter(null, batchSize)
        var forgotten = 0

        while (after.isNotEmpty()) {
            val alive = devices.existing(after)
            forgotten += deviceCursors.forget(after.filterNot { it in alive })
            after = deviceCursors.deviceIdsAfter(after.last(), batchSize)
        }
        return forgotten
    }
}
