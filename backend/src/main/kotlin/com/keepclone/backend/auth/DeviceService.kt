package com.keepclone.backend.auth

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.time.Instant
import java.util.UUID

@Service
class DeviceService(
    private val devices: DeviceRepository,
    private val secrets: OpaqueSecrets,
    private val properties: DeviceProperties,
) {

    @Transactional(readOnly = true)
    fun list(accountId: UUID): List<Device> =
        devices.findAllByAccountIdOrderByCreatedAtAsc(accountId)

    /**
     * Resolves a bearer token to the device holding it, or null if no device
     * does.
     *
     * Refreshing `last_seen_at` happens here rather than in `sync/` so that
     * liveness reflects *any* authenticated request. It is throttled by
     * [DeviceProperties.lastSeenRefreshInterval]: the client polls every five
     * seconds, and a write per poll would be the most frequent write in the
     * system for a value nothing reads at that resolution.
     */
    @Transactional
    fun authenticate(token: String): Device? {
        val device = devices.findByTokenHash(secrets.hash(token)) ?: return null
        val now = Instant.now()
        if (device.lastSeenAt.plus(properties.lastSeenRefreshInterval).isBefore(now)) {
            device.lastSeenAt = now
            devices.save(device)
        }
        return device
    }

    /**
     * Signs a device out for good by removing its row, which invalidates its
     * token on the next request.
     *
     * This is also a garbage-collection lever, not only a security one: a
     * device's cursor pins every tombstone it has not pulled past, so removing
     * a device that is never coming back is what lets those tombstones go
     * (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). Sync notices on
     * its next pass and drops the orphaned cursor itself.
     *
     * Revoking the caller's own device is allowed -- it is how "sign out"
     * works from the devices list.
     *
     * @return whether a device was removed, so the caller can answer 404
     *   rather than pretend.
     */
    @Transactional
    fun revoke(id: UUID, accountId: UUID): Boolean =
        devices.deleteByIdAndAccountId(id, accountId) > 0

    /**
     * Signs out every device silent past [DeviceProperties.inactiveAfter].
     *
     * On its next launch such a device re-authenticates and bootstraps from
     * scratch, which is also the moment its stale queued edits are reconciled
     * against what still exists.
     *
     * @return how many were signed out.
     */
    @Transactional
    fun signOutInactive(): Int {
        val cutoff = Instant.now().minus(properties.inactiveAfter)
        val stale = devices.findAllByLastSeenAtBefore(cutoff)
        devices.deleteAll(stale)
        return stale.size
    }
}
