package com.keepclone.backend.account

import com.keepclone.backend.account.dto.CreateAccountResponse
import org.springframework.http.HttpStatus
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.ResponseStatus
import org.springframework.web.bind.annotation.RestController

/**
 * The one anonymous call this slice serves: creating an account.
 *
 * The registration gate sits here rather than in the service because it is
 * about who may ask over HTTP, not about whether an account can exist -- an
 * operator on a closed server still provisions accounts through
 * [RegistrationService].
 */
@RestController
class RegistrationController(
    private val registrationService: RegistrationService,
    private val policy: RegistrationPolicy,
) {

    /**
     * Creates an account and returns its first API key.
     *
     * @throws RegistrationClosedException when the operator has closed
     *   registration, in which case keys are handed out out of band.
     */
    @PostMapping("/accounts")
    @ResponseStatus(HttpStatus.CREATED)
    fun createAccount(): CreateAccountResponse {
        if (!policy.isOpen()) throw RegistrationClosedException()
        val account = registrationService.register()
        return CreateAccountResponse(
            accountId = account.accountId,
            apiKey = account.apiKey,
        )
    }
}
