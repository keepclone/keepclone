package com.keepclone.backend.account

import com.keepclone.backend.account.dto.KeyMaterialResponse
import com.keepclone.backend.account.dto.StoreKeyMaterialRequest
import com.keepclone.backend.auth.AuthenticatedDevice
import jakarta.validation.Valid
import org.springframework.http.HttpStatus
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.PutMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.ResponseStatus
import org.springframework.web.bind.annotation.RestController

/**
 * The account's wrapped keyring, in and out.
 *
 * Every call needs a device token, so an attacker needs a working API key
 * before they can even see the sealed blob -- one more barrier in front of an
 * offline guess at a passphrase (`doc/encryption.md`).
 *
 * The account comes from the authenticated principal, so there is no request a
 * caller could shape to read or overwrite someone else's keys.
 *
 * **Which verb a client uses is what says what it means.** `POST` adopts an
 * account that has no keys and `PUT` rewraps an account that has some; each
 * refuses the other's case. Riding the intent on the verb rather than on a
 * flag is what stops a future client from adopting an account by forgetting
 * to set something.
 */
@RestController
@RequestMapping("/account/key-material")
class KeyMaterialController(private val keyMaterial: KeyMaterialService) {

    @GetMapping
    fun read(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
    ): KeyMaterialResponse =
        KeyMaterialResponse(materialJson = keyMaterial.read(caller.accountId))

    /**
     * Adoption: the account's first key material, and only ever its first.
     *
     * A second one is refused with 409, whichever device sent it and however
     * closely the two arrived -- the losing device opens what the winner
     * stored rather than replacing it.
     */
    @PostMapping
    @ResponseStatus(HttpStatus.NO_CONTENT)
    fun create(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: StoreKeyMaterialRequest,
    ) {
        keyMaterial.create(caller.accountId, request.materialJson)
    }

    /**
     * A rewrap: one document per account, replaced whole, so a client that
     * retries after a lost response lands in the same state as one that did
     * not.
     *
     * It creates nothing. An account with no key material answers 404, which
     * is the same answer `GET` gives it and means the same thing.
     */
    @PutMapping
    @ResponseStatus(HttpStatus.NO_CONTENT)
    fun replace(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: StoreKeyMaterialRequest,
    ) {
        keyMaterial.replace(caller.accountId, request.materialJson)
    }
}
