package com.keepclone.backend.account

import jakarta.persistence.Column
import jakarta.persistence.Entity
import jakarta.persistence.Id
import jakarta.persistence.Table
import java.time.Instant
import java.util.UUID

/**
 * One self-hosted user. Everything else in the schema hangs off this id, and
 * every query is filtered by it -- that filter is the whole of the data
 * isolation story.
 *
 * There is no email, no password and no profile
 * (`doc/adr/0019-api-keys-not-passwords.md`): an account is a random id, and
 * the credential that reaches it is an [com.keepclone.backend.auth.AccountKey].
 * Keeping this row free of personal data is not tidiness -- it is what lets
 * `doc/security.md` say the server holds none at all.
 */
@Entity
@Table(name = "accounts")
class Account(
    @Id
    var id: UUID = UUID.randomUUID(),

    @Column(name = "created_at", nullable = false)
    var createdAt: Instant = Instant.now(),

    /**
     * The highest sequence this account has allocated; 0 before its first
     * write.
     *
     * Read and written only through `SnapshotsRepository.nextSeq`, under the
     * account's advisory lock -- which increments and returns in one
     * statement, so what a caller receives is the sequence just handed out
     * rather than the next free one. It lives here rather than in a Postgres
     * sequence because a sequence does not roll back: a failed push would
     * burn numbers, and a client cannot tell a burned number apart from a
     * change another device made.
     */
    @Column(name = "last_seq", nullable = false)
    var lastSeq: Long = 0,

    /**
     * The most this account may store, snapshots and blobs together; null
     * when nothing has bounded this account in particular.
     *
     * Written by nothing in this application. An operator sets it by hand,
     * and a hosted plan will
     * (`doc/adr/0036-a-hosted-plan-is-a-blind-signed-entitlement.md`). Read
     * through [StorageCeiling], which is where a limit that has lapsed, or
     * was never set, falls back to the deployment's default.
     */
    @Column(name = "storage_limit_bytes")
    var storageLimitBytes: Long? = null,

    /**
     * When [storageLimitBytes] stops applying; null when it does not lapse.
     */
    @Column(name = "storage_limit_until")
    var storageLimitUntil: Instant? = null,
)
