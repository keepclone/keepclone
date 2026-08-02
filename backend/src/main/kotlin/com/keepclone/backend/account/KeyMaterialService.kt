package com.keepclone.backend.account

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/** An account that has never uploaded key material. */
class KeyMaterialMissingException : RuntimeException("no key material")

/**
 * Storing and returning an account's wrapped keyring, and nothing more.
 *
 * The whole of the server's involvement in encryption is here: it holds one
 * string per account and gives it back. There is deliberately no validation,
 * no parsing and no default -- inventing key material would mean inventing
 * keys, which is the one thing this design forbids
 * (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
 */
@Service
class KeyMaterialService(private val keyMaterial: KeyMaterialRepository) {

    /**
     * @throws KeyMaterialMissingException when the account has none, which is
     *   a real answer rather than a fault: an account created before this
     *   existed has no keys, and only the client can decide what to do about
     *   that.
     */
    @Transactional(readOnly = true)
    fun read(accountId: UUID): String =
        keyMaterial.findById(accountId)
            .orElseThrow { KeyMaterialMissingException() }
            .materialJson

    /**
     * Replaces whatever the account had.
     *
     * A blind replace, because the only thing that rewrites key material is a
     * device that just rewrapped the keyring it already holds -- and the
     * server cannot tell a newer document from an older one without reading
     * both, which it will not do.
     */
    @Transactional
    fun store(accountId: UUID, materialJson: String) {
        keyMaterial.save(
            KeyMaterial(accountId = accountId, materialJson = materialJson),
        )
    }
}
