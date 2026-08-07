package com.keepclone.backend.auth.dto

import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.Size
import java.time.Instant
import java.util.UUID

data class EnrolRequest(
    @field:NotBlank @field:Size(max = 200) val apiKey: String,
    @field:NotBlank @field:Size(max = 64) val deviceId: String,
)

/**
 * The token has no expiry by design -- a device stays enrolled until someone
 * revokes it, matching what people expect from a notes app.
 */
data class EnrolResponse(
    val token: String,
    val accountId: UUID,
    val deviceId: String,
)

/** One API key, described without revealing it. */
data class ApiKeyResponse(
    val id: UUID,
    val createdAt: Instant,
    val lastUsedAt: Instant?,
)

data class MintedApiKeyResponse(
    val id: UUID,
    val apiKey: String,
)

/**
 * One enrolled device.
 *
 * Carries no name: that lives in the account's encrypted `devices` record,
 * matched to this row by [deviceId]. [current] saves the client comparing
 * against its own id to work out which row it is looking at.
 */
data class DeviceResponse(
    val id: UUID,
    val deviceId: String,
    val createdAt: Instant,
    val lastSeenAt: Instant,
    val current: Boolean,
)
