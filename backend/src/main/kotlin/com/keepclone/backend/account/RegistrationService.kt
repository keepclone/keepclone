package com.keepclone.backend.account

import com.keepclone.backend.auth.AccountKeyService
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/** Account creation attempted on a server whose operator has closed it. */
class RegistrationClosedException : RuntimeException("registration is closed")

/** A newly created account, with the only copy of its first API key. */
data class NewAccount(
    val accountId: UUID,
    val apiKey: String,
)

/**
 * Creating an account, which is this slice's own act -- the row belongs here.
 *
 * The one thing it cannot do itself is issue the credential that will reach
 * the account, so it asks `auth/` for exactly that and nothing more. That call
 * is the only edge from `account/` into `auth/`
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 */
@Service
class RegistrationService(
    private val accounts: AccountRepository,
    private val accountKeys: AccountKeyService,
) {

    /**
     * Creates an account and mints its first API key.
     *
     * Deliberately ungated: whether *strangers* may register is a property of
     * the HTTP edge ([RegistrationPolicy]), not of account creation, so an
     * operator provisioning an account out of band on a closed server goes
     * through here.
     *
     * The key is returned in the clear here and nowhere else: only its hash is
     * stored, so this response is the single moment it exists on the server.
     */
    @Transactional
    fun register(): NewAccount {
        val account = accounts.saveAndFlush(Account())
        return NewAccount(
            accountId = account.id,
            apiKey = accountKeys.mint(account.id).apiKey,
        )
    }
}
