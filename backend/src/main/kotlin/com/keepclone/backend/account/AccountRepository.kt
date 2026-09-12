package com.keepclone.backend.account

import org.springframework.data.jpa.repository.JpaRepository
import org.springframework.data.jpa.repository.Query
import org.springframework.data.repository.query.Param
import java.time.Instant
import java.util.UUID

interface AccountRepository : JpaRepository<Account, UUID> {

    /**
     * Reads `last_seq` and holds the row against sequence allocation for the
     * rest of the calling transaction; null when there is no such account.
     *
     * Native because the lock mode is the point and JPA cannot name it:
     * `PESSIMISTIC_WRITE` renders as `for update`, which additionally
     * conflicts with the `for key share` any insert referencing this account
     * takes, and would queue an unrelated attachment upload behind a caller
     * that only needs pushes held. Reached through [AccountSequence], which is
     * where the reasoning is.
     */
    @Query(
        value = """
            select last_seq from accounts
            where id = :accountId
            for no key update
        """,
        nativeQuery = true,
    )
    fun lockAndReadLastSeq(@Param("accountId") accountId: UUID): Long?

    /**
     * Reads the account's own storage limit and holds the row for the rest of
     * the calling transaction; null when there is no such account.
     *
     * The same lock mode as [lockAndReadLastSeq], for the same reason, and
     * held for a different one: a second writer asking whether it fits waits
     * here until the first has stored what it was told fits, so two cannot
     * both spend the last of the room. Reached through [StorageCeiling],
     * which is where the reasoning is.
     */
    @Query(
        value = """
            select storage_limit_bytes as limitBytes,
                   storage_limit_until as limitUntil
            from accounts
            where id = :accountId
            for no key update
        """,
        nativeQuery = true,
    )
    fun lockAndReadStorageLimit(
        @Param("accountId") accountId: UUID,
    ): StorageLimitColumns?
}

/** The two limit columns of one account row, exactly as stored. */
interface StorageLimitColumns {
    val limitBytes: Long?
    val limitUntil: Instant?
}
