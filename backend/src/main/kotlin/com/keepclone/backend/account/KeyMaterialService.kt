package com.keepclone.backend.account

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/** An account that has never uploaded key material. */
class KeyMaterialMissingException : RuntimeException("no key material")

/** An account whose key material already exists and may not be created again. */
class KeyMaterialExistsException : RuntimeException("key material exists")

/**
 * Storing and returning an account's wrapped keyring, and nothing more.
 *
 * The whole of the server's involvement in encryption is here: it holds one
 * string per account and gives it back. There is deliberately no validation,
 * no parsing and no default -- inventing key material would mean inventing
 * keys, which is the one thing this design forbids
 * (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
 *
 * Creating and replacing are separate operations because they mean different
 * things and one of them is unrecoverable if it happens by accident: a device
 * adopting a keyless account must never overwrite material another device put
 * there a moment earlier, because the records it has already sealed under its
 * own keyring would become unreadable to everyone. The guard is existence and
 * never content -- the server still does not look inside the document.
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
     * Stores the account's first key material.
     *
     * @throws KeyMaterialExistsException when the account already has some,
     *   which is the losing side of two devices adopting one keyless account:
     *   what is stored stays byte for byte as the winner wrote it, and the
     *   loser has to open that instead.
     */
    @Transactional
    fun create(accountId: UUID, materialJson: String) {
        if (keyMaterial.insertIfAbsent(accountId, materialJson) == 0) {
            throw KeyMaterialExistsException()
        }
    }

    /**
     * Replaces whatever the account had.
     *
     * A blind overwrite of the document, because the only thing that rewrites
     * key material is a device that just rewrapped the keyring it already
     * holds -- and the server cannot tell a newer document from an older one
     * without reading both, which it will not do. What it can tell is whether
     * there is anything to rewrap at all.
     *
     * @throws KeyMaterialMissingException when the account has none, so a
     *   rewrap can never quietly become an adoption.
     */
    @Transactional
    fun replace(accountId: UUID, materialJson: String) {
        if (keyMaterial.replaceExisting(accountId, materialJson) == 0) {
            throw KeyMaterialMissingException()
        }
    }
}
