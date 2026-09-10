package com.keepclone.backend.account

import org.springframework.data.jpa.repository.JpaRepository
import org.springframework.data.jpa.repository.Query
import org.springframework.data.repository.query.Param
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
}
