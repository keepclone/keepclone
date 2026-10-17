package com.keepclone.backend.sync

import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository
import java.util.UUID

/**
 * The `sync_log_identities` table: which log each account's devices are
 * reading (`V6__sync_log_identities.sql` says why it exists).
 *
 * Plain SQL beside [SnapshotsRepository], for the same reason: creating a
 * row is an `insert ... on conflict do nothing`, and replacing one is a
 * single statement with nothing to navigate.
 */
@Repository
class LogIdentitiesRepository(private val jdbc: JdbcClient) {

    /**
     * The account's log identity, created with a random value when the
     * account has none yet.
     *
     * Two first calls racing both insert, one of them wins, and both read
     * the winner's: `on conflict do nothing` then a read, so neither sees a
     * value that was never stored.
     */
    fun currentOrCreate(accountId: UUID): UUID {
        jdbc.sql(
            """
            insert into sync_log_identities (account_id, log_id)
            values (:accountId, gen_random_uuid())
            on conflict (account_id) do nothing
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .update()
        return current(accountId)
    }

    /** The account's log identity; the row exists. */
    fun current(accountId: UUID): UUID = jdbc.sql(
        "select log_id from sync_log_identities where account_id = :accountId",
    )
        .param("accountId", accountId)
        .query(UUID::class.java)
        .single()

    /**
     * Gives the account's log a new random identity and answers it. The
     * caller holds the account lock and has found the log restarted.
     */
    fun replace(accountId: UUID): UUID = jdbc.sql(
        """
        update sync_log_identities set log_id = gen_random_uuid()
        where account_id = :accountId
        returning log_id
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .query(UUID::class.java)
        .single()
}
