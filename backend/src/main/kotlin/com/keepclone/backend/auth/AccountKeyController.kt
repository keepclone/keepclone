package com.keepclone.backend.auth

import com.keepclone.backend.auth.dto.ApiKeyResponse
import com.keepclone.backend.auth.dto.MintedApiKeyResponse
import org.springframework.http.HttpStatus
import org.springframework.http.ResponseEntity
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.DeleteMapping
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.ResponseStatus
import org.springframework.web.bind.annotation.RestController
import java.util.UUID

/**
 * Managing the keys that can enrol a device.
 *
 * The account comes from the authenticated principal and never from the path,
 * so a caller can only ever see or revoke its own keys.
 */
@RestController
@RequestMapping("/auth/keys")
class AccountKeyController(private val accountKeys: AccountKeyService) {

    @GetMapping
    fun list(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
    ): List<ApiKeyResponse> =
        accountKeys.list(caller.accountId).map {
            ApiKeyResponse(
                id = it.id,
                createdAt = it.createdAt,
                lastUsedAt = it.lastUsedAt,
            )
        }

    /**
     * Mints a key, returning the secret exactly once.
     *
     * This is both "add another device" and "show me my recovery kit again":
     * the key in a kit cannot be read back, so displaying one means issuing a
     * fresh key (`doc/adr/0020-key-management.md`).
     */
    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    fun mint(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
    ): MintedApiKeyResponse {
        val minted = accountKeys.mint(caller.accountId)
        return MintedApiKeyResponse(id = minted.id, apiKey = minted.apiKey)
    }

    @DeleteMapping("/{keyId}")
    fun revoke(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @PathVariable keyId: UUID,
    ): ResponseEntity<Void> {
        val revoked = accountKeys.revoke(keyId, caller.accountId)
        val status = if (revoked) HttpStatus.NO_CONTENT else HttpStatus.NOT_FOUND
        return ResponseEntity.status(status).build()
    }
}
