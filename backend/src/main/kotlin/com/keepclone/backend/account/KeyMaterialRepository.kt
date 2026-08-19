package com.keepclone.backend.account

import org.springframework.data.jpa.repository.JpaRepository
import org.springframework.data.jpa.repository.Modifying
import org.springframework.data.jpa.repository.Query
import org.springframework.data.repository.query.Param
import java.util.UUID

/**
 * Keyed by account id, so there is no lookup that is not already scoped to one
 * account -- the isolation is the primary key rather than a filter a query
 * could omit.
 *
 * The two writes are single conditional statements whose affected-row count is
 * the whole answer, rather than a read followed by a `save`. That is what
 * makes adoption safe under two devices at once: neither transaction can see
 * the other's uncommitted row, so a check-then-write would let both through
 * and the later one would overwrite the keyring the earlier device is already
 * sealing records with (`doc/encryption.md`).
 */
interface KeyMaterialRepository : JpaRepository<KeyMaterial, UUID> {

    /**
     * Stores the account's first key material, and refuses to touch material
     * it already has.
     *
     * @return 1 when the row was created, 0 when the account already had one.
     */
    @Modifying
    @Query(
        value = """
            insert into account_key_material (account_id, material_json)
            values (:accountId, :materialJson)
            on conflict (account_id) do nothing
        """,
        nativeQuery = true,
    )
    fun insertIfAbsent(
        @Param("accountId") accountId: UUID,
        @Param("materialJson") materialJson: String,
    ): Int

    /**
     * Replaces what the account has, and creates nothing.
     *
     * @return 1 when the row was replaced, 0 when the account had none.
     */
    @Modifying
    @Query(
        value = """
            update account_key_material set material_json = :materialJson
            where account_id = :accountId
        """,
        nativeQuery = true,
    )
    fun replaceExisting(
        @Param("accountId") accountId: UUID,
        @Param("materialJson") materialJson: String,
    ): Int
}
