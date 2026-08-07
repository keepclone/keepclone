package com.keepclone.backend.auth

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/** A freshly minted key: its row, and the only copy of the secret itself. */
data class MintedKey(
    val id: UUID,
    val apiKey: String,
)

@Service
class AccountKeyService(
    private val accountKeys: AccountKeyRepository,
    private val secrets: OpaqueSecrets,
) {

    /**
     * Mints a key for [accountId].
     *
     * The returned secret exists nowhere else -- only its hash is stored, so a
     * caller that drops this value cannot recover it.
     */
    @Transactional
    fun mint(accountId: UUID): MintedKey {
        val apiKey = secrets.newApiKey()
        val saved = accountKeys.save(
            AccountKey(accountId = accountId, keyHash = secrets.hash(apiKey)),
        )
        return MintedKey(id = saved.id, apiKey = apiKey)
    }

    @Transactional(readOnly = true)
    fun list(accountId: UUID): List<AccountKey> =
        accountKeys.findAllByAccountIdOrderByCreatedAtAsc(accountId)

    /**
     * Revokes a key, so it can no longer enrol anything.
     *
     * Devices it already enrolled keep working: they hold tokens, not keys, so
     * revoking is not a logout ([AccountKey]). Removing an account's *last*
     * key is allowed and does not strand it -- any enrolled device can mint
     * another, and a caller with no devices could not have reached this code.
     *
     * @return whether a key was removed, so the caller can answer 404 rather
     *   than pretend.
     */
    @Transactional
    fun revoke(id: UUID, accountId: UUID): Boolean =
        accountKeys.deleteByIdAndAccountId(id, accountId) > 0
}
