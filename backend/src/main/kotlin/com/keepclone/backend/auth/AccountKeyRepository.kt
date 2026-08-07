package com.keepclone.backend.auth

import org.springframework.data.jpa.repository.JpaRepository
import java.util.UUID

interface AccountKeyRepository : JpaRepository<AccountKey, UUID> {
    fun findByKeyHash(keyHash: String): AccountKey?

    fun findAllByAccountIdOrderByCreatedAtAsc(accountId: UUID): List<AccountKey>

    /**
     * Scoped by account so a caller cannot delete a key it does not own by
     * guessing an id -- the filter is the isolation, not the lookup.
     */
    fun deleteByIdAndAccountId(id: UUID, accountId: UUID): Long

    fun countByAccountId(accountId: UUID): Long
}
