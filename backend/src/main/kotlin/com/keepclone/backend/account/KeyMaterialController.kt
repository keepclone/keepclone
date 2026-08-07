package com.keepclone.backend.account

import com.keepclone.backend.account.dto.KeyMaterialResponse
import com.keepclone.backend.account.dto.StoreKeyMaterialRequest
import com.keepclone.backend.auth.AuthenticatedDevice
import jakarta.validation.Valid
import org.springframework.http.HttpStatus
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PutMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.ResponseStatus
import org.springframework.web.bind.annotation.RestController

/**
 * The account's wrapped keyring, in and out.
 *
 * Both calls need a device token, so an attacker needs a working API key
 * before they can even see the sealed blob -- one more barrier in front of an
 * offline guess at a passphrase (`doc/encryption.md`).
 *
 * The account comes from the authenticated principal, so there is no request a
 * caller could shape to read or overwrite someone else's keys.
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
     * `PUT` rather than `POST`: one document per account, replaced whole, and
     * a client that retries a rewrap after a lost response must land in the
     * same state as one that did not.
     */
    @PutMapping
    @ResponseStatus(HttpStatus.NO_CONTENT)
    fun store(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: StoreKeyMaterialRequest,
    ) {
        keyMaterial.store(caller.accountId, request.materialJson)
    }
}
