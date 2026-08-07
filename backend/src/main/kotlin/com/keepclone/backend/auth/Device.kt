package com.keepclone.backend.auth

import jakarta.persistence.Column
import jakarta.persistence.Entity
import jakarta.persistence.Id
import jakarta.persistence.Table
import java.time.Instant
import java.util.UUID

/**
 * One client installation, registered when it enrols.
 *
 * The sync contract carries no device identifier at all -- not in request
 * bodies and not on a change-log row. A device is identified purely by the
 * token it authenticates with.
 *
 * There is no name here. A device's human-readable name is personal data, so
 * it lives in the account's `devices` record, encrypted and synced like
 * everything else and keyed by [deviceId]
 * (`doc/adr/0019-api-keys-not-passwords.md`).
 *
 * [tokenHash] holds a SHA-256 of the bearer token, never the token itself: a
 * database dump alone cannot be replayed as a login.
 *
 * This row holds no sync state. How far a device has pulled is sync's
 * business and lives in sync's own table
 * (`doc/adr/0025-backend-slices-own-their-tables.md`) -- but [lastSeenAt] is
 * still load-bearing for it, indirectly: a device left inactive long enough is
 * signed out from here, and that is what stops it pinning tombstones forever.
 */
@Entity
@Table(name = "devices")
class Device(
    @Id
    var id: UUID = UUID.randomUUID(),

    @Column(name = "account_id", nullable = false)
    var accountId: UUID = UUID.randomUUID(),

    @Column(name = "device_id", nullable = false)
    var deviceId: String = "",

    /**
     * Which key enrolled this device. Deliberately not a cascade: revoking a
     * key must leave the devices it enrolled signed in.
     */
    @Column(name = "enrolled_via_key_id")
    var enrolledViaKeyId: UUID? = null,

    @Column(name = "token_hash", nullable = false)
    var tokenHash: String = "",

    @Column(name = "created_at", nullable = false)
    var createdAt: Instant = Instant.now(),

    @Column(name = "last_seen_at", nullable = false)
    var lastSeenAt: Instant = Instant.now(),
)
