package com.keepclone.backend.auth.dto

import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.Size
import java.time.Instant
import java.util.UUID

/**
 * What an unauthenticated client may learn about a server.
 *
 * It exists so the app can confirm a URL points at a keepclone server before
 * anyone pastes a secret into it, and so it knows whether to offer "create an
 * account" ([registrationOpen]) or only "paste a key"
 * (`doc/adr/0019-api-keys-not-passwords.md`).
 */
data class ServerInfoResponse(
    val registrationOpen: Boolean,
    val service: String = "keepclone",
)

/**
 * A new account and the only copy of its first API key.
 *
 * The key is never retrievable again -- the server keeps a hash. A client that
 * loses this response has to mint a fresh key from a device that is already
 * enrolled.
 */
data class CreateAccountResponse(
    val accountId: UUID,
    val apiKey: String,
)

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
 * A ceiling on the wrapped keyring, generous by two orders of magnitude.
 *
 * Two wraps of a keyring come to well under a kilobyte, and the format's room
 * to grow is a handful more wraps -- so this refuses an account using its one
 * unbounded row as free storage, and refuses nothing a client would ever
 * legitimately send. It is a size check and not a format check: the server
 * still never looks inside.
 */
private const val KEY_MATERIAL_MAX_LENGTH = 16384

/**
 * The account's wrapped keyring, exactly as some client wrote it.
 *
 * A string rather than an embedded JSON object, deliberately: the server
 * relays a document it does not parse, and typing it as a string is what stops
 * a future Jackson version from re-serializing it into something that no
 * longer authenticates (`doc/encryption.md`).
 */
data class KeyMaterialResponse(
    val materialJson: String,
)

data class StoreKeyMaterialRequest(
    @field:NotBlank
    @field:Size(max = KEY_MATERIAL_MAX_LENGTH)
    val materialJson: String,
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
