package com.keepclone.backend.account

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/** An account that has never uploaded key material. */
class KeyMaterialMissingException : RuntimeException("no key material")

/** An account whose key material already exists and may not be created again. */
class KeyMaterialExistsException : RuntimeException("key material exists")

/** An account that has written to its log, and so may not be adopted. */
class AccountHasRecordsException : RuntimeException("account has records")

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
 *
 * [create] and [restore] both fill an empty slot and differ only in what the
 * caller is claiming. Adoption is a device saying "this account has no keys
 * and I am generating some", which is destructive on an account that has
 * written; a repair is a device saying "I hold this account's keyring and the
 * server has lost it", which is the only way such an account comes back. The
 * server cannot tell those apart from the request, so the client says which
 * it means by the route it calls -- and only adoption is refused once the
 * account has written.
 */
@Service
class KeyMaterialService(
    private val keyMaterial: KeyMaterialRepository,
    private val accounts: AccountRepository,
) {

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
     * Adoption: stores the key material of an account that has never had any.
     *
     * @throws AccountHasRecordsException when the account has written to its
     *   log, because adopting it would seal everything from here under keys
     *   that open none of what is already stored. Every legitimate adoption
     *   happens on an untouched log -- an account cannot push before it has
     *   keys -- so an account with records and no key material is a server
     *   that lost the row, and the way back is [restore] from a device that
     *   still holds the keyring.
     * @throws KeyMaterialExistsException when the account already has some,
     *   which is the losing side of two devices adopting one keyless account:
     *   what is stored stays byte for byte as the winner wrote it, and the
     *   loser has to open that instead.
     */
    @Transactional
    fun create(accountId: UUID, materialJson: String) {
        // Before the insert, so an account that has written is refused
        // whether or not the slot is free.
        if (hasWritten(accountId)) throw AccountHasRecordsException()
        restore(accountId, materialJson)
    }

    /**
     * Puts an account's key material back, from a device that still holds the
     * keyring it was wrapping.
     *
     * The same write as [create] without the records guard, because a repair
     * is only ever needed on an account that has written: the operator
     * restored a backup that did not carry the row
     * (`doc/security.md`). It creates and never replaces, so a device that
     * arrives second finds the slot taken rather than overwriting it.
     *
     * @throws KeyMaterialExistsException when another device put the keys
     *   back first, which leaves the account holding keys either way.
     */
    @Transactional
    fun restore(accountId: UUID, materialJson: String) {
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

    /**
     * Whether this account has ever allocated a sequence, from the counter on
     * its own row.
     *
     * `accounts.last_seq` and never the log: counting records would mean this
     * slice reaching into `sync`, and reading one would mean the server
     * looking inside a snapshot, which is the property everything else rests
     * on (`doc/adr/0001-server-never-reads-note-content.md`).
     *
     * An account that is not there has written nothing, which is the honest
     * answer -- and unreachable anyway, since the caller authenticated as it.
     */
    private fun hasWritten(accountId: UUID): Boolean =
        accounts.findById(accountId).map { it.lastSeq > 0 }.orElse(false)
}
