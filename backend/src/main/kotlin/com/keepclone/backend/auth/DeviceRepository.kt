package com.keepclone.backend.auth

import org.springframework.data.domain.Limit
import org.springframework.data.jpa.repository.JpaRepository
import org.springframework.data.jpa.repository.Query
import org.springframework.data.repository.query.Param
import java.time.Instant
import java.util.UUID

interface DeviceRepository : JpaRepository<Device, UUID> {
    fun findByAccountIdAndDeviceId(accountId: UUID, deviceId: String): Device?

    fun findByTokenHash(tokenHash: String): Device?

    fun findAllByAccountId(accountId: UUID): List<Device>

    fun findAllByAccountIdOrderByCreatedAtAsc(accountId: UUID): List<Device>

    /**
     * Scoped by account so a caller cannot sign out someone else's device by
     * guessing an id -- the filter is the isolation, not the lookup.
     */
    fun deleteByIdAndAccountId(id: UUID, accountId: UUID): Long

    /** Devices silent long enough to be signed out rather than waited for. */
    fun findAllByLastSeenAtBefore(cutoff: Instant): List<Device>

    /**
     * Which of [ids] name a device that still exists.
     *
     * Projects the id rather than loading entities: the caller is asking a
     * membership question about a page of ids, and has no use for the rows.
     */
    @Query("select device.id from Device device where device.id in :ids")
    fun findIdsIn(@Param("ids") ids: Collection<UUID>): List<UUID>

    /**
     * Whether this account has any device at all.
     *
     * Answers with a boolean rather than the rows: the caller is asking
     * whether there is anyone left to wait for, and it needs no index of
     * its own -- `uq_auth_devices_account_device` leads with `account_id`.
     */
    fun existsByAccountId(accountId: UUID): Boolean

    /**
     * Enrolments from [createdAt] onwards, oldest first, for a delta scan.
     *
     * Ordered by `(created_at, id)` rather than by time alone so the caller
     * has a key it can always resume from: `created_at` is not unique, and a
     * page whose rows all share one instant leaves a time-only cursor with
     * nowhere to go.
     */
    fun findAllByCreatedAtGreaterThanEqualOrderByCreatedAtAscIdAsc(
        createdAt: Instant,
        limit: Limit,
    ): List<Device>

    /**
     * The same scan, resumed strictly after one row of it.
     *
     * The pair is the key. Comparing `created_at` alone cannot express
     * "after this row" when several rows share the instant — the caller
     * would either re-read them forever or step over the ones it has not
     * seen — so the tie is broken on `id`, which is unique.
     *
     * Declared rather than derived because Spring Data has no method-name
     * form for a row comparison; the `or` and its bracketing are the whole
     * point and must not be flattened.
     */
    @Query(
        """
        select device from Device device
        where device.createdAt > :createdAt
           or (device.createdAt = :createdAt and device.id > :afterDeviceRowId)
        order by device.createdAt asc, device.id asc
        """,
    )
    fun findAllEnrolledAfter(
        @Param("createdAt") createdAt: Instant,
        @Param("afterDeviceRowId") afterDeviceRowId: UUID,
        limit: Limit,
    ): List<Device>
}
