package com.keepclone.backend.auth

import org.springframework.stereotype.Component
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/**
 * Issues and hashes every opaque secret this server hands out: the API keys
 * that enrol a device, and the bearer tokens that authenticate its requests.
 *
 * They are one concept deliberately. Both are 256 bits of randomness rather
 * than a signed claim (JWT): that buys instant revocation (delete the row) and
 * removes any need for an expiry or refresh flow, at the cost of one indexed
 * lookup per request -- the right trade for a self-hosted app syncing a
 * handful of devices.
 *
 * Hashing is a plain SHA-256, not BCrypt: the input is full-entropy random
 * output, so the slow-hash protection against guessing a low-entropy secret
 * buys nothing and would cost a KDF run on every authenticated request. It is
 * also why nothing here needs a constant-time comparison against a decoy --
 * there is no guessable secret left in the auth path
 * (`doc/adr/0019-api-keys-not-passwords.md`).
 */
@Component
class OpaqueSecrets {

    private val random = SecureRandom()
    private val encoder: Base64.Encoder = Base64.getUrlEncoder().withoutPadding()

    /** A bearer token, returned once when a device enrols. */
    fun newDeviceToken(): String = randomSecret()

    /**
     * An API key, tagged so that secret scanners can recognise one that leaks
     * into a commit or a chat log. The prefix is not a secret and is included
     * in the hashed value like any other character.
     */
    fun newApiKey(): String = API_KEY_PREFIX + randomSecret()

    fun hash(secret: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(secret.toByteArray(Charsets.UTF_8))
            .joinToString(separator = "") { "%02x".format(it) }

    private fun randomSecret(): String {
        val bytes = ByteArray(SECRET_BYTES)
        random.nextBytes(bytes)
        return encoder.encodeToString(bytes)
    }

    private companion object {
        const val SECRET_BYTES = 32
        const val API_KEY_PREFIX = "kc_"
    }
}
