package com.keepclone.backend.auth

import org.springframework.data.domain.Limit
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.time.Instant
import java.util.UUID

/** One enrolled device, in the only terms another slice needs it. */
data class EnrolledDevice(
    val deviceRowId: UUID,
    val accountId: UUID,
    val enrolledAt: Instant,
)

/**
 * What this slice will answer about the devices it holds, and the whole of it.
 *
 * Every question is shaped so the caller cannot turn it into "give me
 * everything": one takes a set of ids and answers which of *those* exist, one
 * takes a point in time and a limit, and one takes a single account and
 * answers yes or no. None enumerates
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 *
 * Nothing here knows why anyone is asking. `sync/` uses these to keep its own
 * cursor table honest; this slice is unaware that it does.
 */
@Service
class DeviceDirectory(private val devices: DeviceRepository) {

    /**
     * Which of [deviceRowIds] are still enrolled.
     *
     * Membership only: the answer is a subset of what the caller already
     * named, so it reveals nothing about devices the caller had not seen.
     */
    @Transactional(readOnly = true)
    fun existing(deviceRowIds: Collection<UUID>): Set<UUID> {
        if (deviceRowIds.isEmpty()) return emptySet()
        return devices.findIdsIn(deviceRowIds).toSet()
    }

    /**
     * Devices enrolled at or after [enrolledAt], oldest first, at most [limit].
     *
     * `created_at` and not a modification time: re-enrolling from a known
     * device rotates its token on the existing row without touching
     * `created_at`, and such a device is not new to anyone asking this.
     *
     * Inclusive at the lower bound so a caller resuming from the last row it
     * saw cannot step over rows sharing that instant. It gets that row again,
     * which every caller here is expected to tolerate.
     */
    @Transactional(readOnly = true)
    fun enrolledSince(enrolledAt: Instant, limit: Int): List<EnrolledDevice> =
        devices.findAllByCreatedAtGreaterThanEqualOrderByCreatedAtAsc(
            enrolledAt,
            Limit.of(limit),
        ).map { EnrolledDevice(it.id, it.accountId, it.createdAt) }

    /**
     * Whether [accountId] still holds any enrolled device.
     *
     * A boolean about an account the caller already named, for the same
     * reason the two above are shaped as they are: it says nothing about
     * devices, how many there are or whose they might be, and it cannot be
     * walked into a list.
     *
     * False is a real answer here, not a lookup that came back empty. The
     * last device of an account is signed out after 90 days of silence, and
     * an account can sit in that state until someone enrols again with the
     * recovery kit -- which is why a caller may act on it rather than
     * treating it as missing data.
     */
    @Transactional(readOnly = true)
    fun hasDevices(accountId: UUID): Boolean =
        devices.existsByAccountId(accountId)
}
