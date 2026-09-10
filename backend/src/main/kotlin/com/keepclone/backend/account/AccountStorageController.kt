package com.keepclone.backend.account

import com.keepclone.backend.account.dto.AccountStorageResponse
import com.keepclone.backend.auth.AuthenticatedDevice
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RestController

/**
 * What the authenticated account is storing.
 *
 * The account comes from the principal and there is no path or body a
 * caller could shape to ask about another one, so isolation is not a filter
 * anybody has to remember. It needs no entry in the security chain either:
 * `/account/storage` is authenticated because it is not on the short public
 * list, and every edit to that list is a chance to make something public by
 * accident.
 *
 * A `GET` with no parameters, because there is nothing to ask -- the
 * question is fully determined by who is asking.
 */
@RestController
@RequestMapping("/account")
class AccountStorageController(private val storage: AccountStorageService) {

    @GetMapping("/storage")
    fun read(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
    ): AccountStorageResponse = storage.storageOf(caller.accountId)
}
