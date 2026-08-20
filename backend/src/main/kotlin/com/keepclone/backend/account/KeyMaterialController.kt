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
 * **Which call a client makes is what says what it means.** `POST` adopts an
 * account that has no keys, `PUT` rewraps an account that has some, and
 * `POST …:restore` puts back keys the server lost; each refuses the others'
 * case. Riding the intent on the route rather than on a flag is what stops a
 * future client from adopting an account by forgetting to set something.
 */
@RestController
@RequestMapping("/account")
class KeyMaterialController(private val keyMaterial: KeyMaterialService) {

    @GetMapping("/key-material")
    fun read(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
    ): KeyMaterialResponse =
        KeyMaterialResponse(materialJson = keyMaterial.read(caller.accountId))

    /**
     * Adoption: the account's first key material, and only ever its first.
     *
     * Two refusals, and they mean different things. **409
     * `account_has_records`** says the account has written to its log, so
     * generating fresh keys for it would strand everything already stored --
     * a caller seeing this is looking at a server that lost the row, and the
     * way back is [restore] from a device that still holds the keyring.
     * **409 `key_material_exists`** says another device adopted first,
     * whichever device sent it and however closely the two arrived; that
     * device opens what the winner stored rather than replacing it.
     */
    @PostMapping("/key-material")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    fun create(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: StoreKeyMaterialRequest,
    ) {
        keyMaterial.create(caller.accountId, request.materialJson)
    }

    /**
     * The repair: key material an enrolled device still holds, put back.
     *
     * Its own route because the server cannot tell it from an adoption --
     * both fill an empty slot on an account that has records, and only the
     * client knows whether it is uploading the account's own keyring or a
     * keyring it has just invented. So the claim rides the route, and the
     * route without the claim keeps the guard.
     *
     * It creates and never replaces: a device arriving after another has
     * already put the keys back gets 409 `key_material_exists`, which leaves
     * the account holding keys either way.
     */
    @PostMapping("/key-material:restore")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    fun restore(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: StoreKeyMaterialRequest,
    ) {
        keyMaterial.restore(caller.accountId, request.materialJson)
    }

    /**
     * A rewrap: one document per account, replaced whole, so a client that
     * retries after a lost response lands in the same state as one that did
     * not.
     *
     * It creates nothing. An account with no key material answers 404, which
     * is the same answer `GET` gives it and means the same thing.
     */
    @PutMapping("/key-material")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    fun replace(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: StoreKeyMaterialRequest,
    ) {
        keyMaterial.replace(caller.accountId, request.materialJson)
    }
}
