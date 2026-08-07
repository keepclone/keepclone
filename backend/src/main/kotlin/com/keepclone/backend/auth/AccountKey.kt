package com.keepclone.backend.auth

import jakarta.persistence.Column
import jakarta.persistence.Entity
import jakarta.persistence.Id
import jakarta.persistence.Table
import java.time.Instant
import java.util.UUID

/**
 * A credential that can enrol a device, and nothing else.
 *
 * An API key is not a session: it is exchanged once for a per-device token and
 * then discarded by the client, so revoking a key stops future enrolments
 * without signing anything out
 * (`doc/adr/0019-api-keys-not-passwords.md`).
 *
 * [keyHash] holds a SHA-256 of the key, never the key itself. Plain SHA-256
 * rather than BCrypt because the input is 256 bits of full-entropy random
 * output -- the same trade [Device.tokenHash]
 * makes, for the same reason.
 *
 * There is deliberately no label. A name a user gives a key would be personal
 * data on a server that holds none; keys are told apart by when they were
 * created and whether they have been used.
 */
@Entity
@Table(name = "account_keys")
class AccountKey(
    @Id
    var id: UUID = UUID.randomUUID(),

    @Column(name = "account_id", nullable = false)
    var accountId: UUID = UUID.randomUUID(),

    @Column(name = "key_hash", nullable = false, unique = true)
    var keyHash: String = "",

    @Column(name = "created_at", nullable = false)
    var createdAt: Instant = Instant.now(),

    /** Null until the key has enrolled something. */
    @Column(name = "last_used_at")
    var lastUsedAt: Instant? = null,
)
