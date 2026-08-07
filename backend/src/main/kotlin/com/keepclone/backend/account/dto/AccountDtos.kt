package com.keepclone.backend.account.dto

import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.Size
import java.util.UUID

/**
 * A new account and the only copy of its first API key.
 *
 * The key is never retrievable again -- the server keeps a hash. A client that
 * loses this response has to mint a fresh key from a device that is already
 * enrolled.
 */
data class CreateAccountResponse(
    val accountId: UUID,
    val apiKey: String,
)

/**
 * A ceiling on the wrapped keyring, generous by two orders of magnitude.
 *
 * Two wraps of a keyring come to well under a kilobyte, and the format's room
 * to grow is a handful more wraps -- so this refuses an account using its one
 * unbounded row as free storage, and refuses nothing a client would ever
 * legitimately send. It is a size check and not a format check: the server
 * still never looks inside.
 */
private const val KEY_MATERIAL_MAX_LENGTH = 16384

/**
 * The account's wrapped keyring, exactly as some client wrote it.
 *
 * A string rather than an embedded JSON object, deliberately: the server
 * relays a document it does not parse, and typing it as a string is what stops
 * a future Jackson version from re-serializing it into something that no
 * longer authenticates (`doc/encryption.md`).
 */
data class KeyMaterialResponse(
    val materialJson: String,
)

data class StoreKeyMaterialRequest(
    @field:NotBlank
    @field:Size(max = KEY_MATERIAL_MAX_LENGTH)
    val materialJson: String,
)
