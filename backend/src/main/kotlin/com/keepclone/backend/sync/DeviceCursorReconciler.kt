package com.keepclone.backend.sync

import com.keepclone.backend.auth.DeviceDirectory
import org.springframework.stereotype.Service
import java.time.Instant
import java.util.UUID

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
 * Both passes page on a key that is unique, so neither can reach a point it
 * cannot resume from.
 */
@Service
class DeviceCursorReconciler(
    private val deviceCursors: DeviceCursorsRepository,
    private val devices: DeviceDirectory,
    private val properties: SyncProperties,
) {

    /**
     * Gives a cursor to devices that enrolled and then went quiet.
     *
     * A device that has pulled once already has a row, so in practice this
     * finds nothing. It exists for the device that enrols, pushes, and never
     * pulls: it holds records it created, and without a cursor pinning them,
     * a tombstone for one of those records could be collected before it ever
     * asks -- leaving it with a local copy of a note deleted elsewhere.
     *
     * Pages on `(created_at, device_row_id)`. The pair is load-bearing: the
     * watermark is a time, but times are not unique, and a page whose rows
     * all bear one instant has no later time to resume from.
     *
     * @return how many cursors were created.
     */
    fun seedMissingCursors(): Int {
        val startedAt = Instant.now()
        val batchSize = properties.maintenanceBatchSize
        var since = deviceCursors.devicesSweptThrough()
            .minus(properties.seedWindowOverlap)
        var after: UUID? = null
        var seeded = 0

        while (true) {
            val page = devices.enrolledSince(since, after, batchSize)
            page.forEach { seeded += deviceCursors.seed(it.deviceRowId, it.accountId) }

            if (page.size < batchSize) {
                // The watermark is where the pass *started*, not where it
                // finished, so an enrolment that landed while it ran is
                // caught next time rather than stepped over.
                deviceCursors.recordDevicesSweptThrough(startedAt)
                return seeded
            }

            // Both halves of the key, because `created_at` is not unique.
            // Carrying the row id is what lets a page whose rows all share
            // one instant be walked through rather than stopped at: there is
            // always a next row, so the loop always advances.
            since = page.last().enrolledAt
            after = page.last().deviceRowId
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
