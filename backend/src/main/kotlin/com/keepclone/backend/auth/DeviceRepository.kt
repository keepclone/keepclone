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

    /** Enrolments from [createdAt] onwards, oldest first, for a delta scan. */
    fun findAllByCreatedAtGreaterThanEqualOrderByCreatedAtAsc(
        createdAt: Instant,
        limit: Limit,
    ): List<Device>
}
