package com.keepclone.backend.auth

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.time.Instant
import java.util.UUID

/** An API key that no account holds. */
class InvalidApiKeyException : RuntimeException("invalid api key")

data class EnrolmentResult(
    val token: String,
    val accountId: UUID,
    val deviceId: String,
)

/**
 * Turning an API key into a device token, which is the whole of enrolment.
 *
 * Both secrets come from [OpaqueSecrets] and both rows live in this slice, so
 * nothing here reaches outside it (`doc/adr/0025-backend-slices-own-their-tables.md`).
 */
@Service
class EnrolmentService(
    private val accountKeys: AccountKeyRepository,
    private val devices: DeviceRepository,
    private val secrets: OpaqueSecrets,
) {

    /**
     * Exchanges an API key for a device token.
     *
     * Enrolling again from a known device rotates its token rather than
     * creating a second row, so `devices` stays one-row-per-installation and
     * the previous token stops working.
     *
     * @throws InvalidApiKeyException if no account holds that key.
     */
    @Transactional
    fun enrol(apiKey: String, deviceId: String): EnrolmentResult {
        val key = accountKeys.findByKeyHash(secrets.hash(apiKey))
            ?: throw InvalidApiKeyException()

        val now = Instant.now()
        key.lastUsedAt = now

        val token = secrets.newDeviceToken()
        val device = devices.findByAccountIdAndDeviceId(key.accountId, deviceId)
            ?.apply {
                this.enrolledViaKeyId = key.id
                this.tokenHash = secrets.hash(token)
                this.lastSeenAt = now
            }
            ?: Device(
                accountId = key.accountId,
                deviceId = deviceId,
                enrolledViaKeyId = key.id,
                tokenHash = secrets.hash(token),
                createdAt = now,
                lastSeenAt = now,
            )
        devices.save(device)

        return EnrolmentResult(
            token = token,
            accountId = key.accountId,
            deviceId = deviceId,
        )
    }
}
