package com.keepclone.backend.account

import jakarta.persistence.Column
import jakarta.persistence.Entity
import jakarta.persistence.Id
import jakarta.persistence.Table
import java.util.UUID

/**
 * An account's keyring, wrapped by a client under a secret this server never
 * sees.
 *
 * Not to be confused with [com.keepclone.backend.auth.AccountKey], which is an
 * API key -- a credential that enrols a device. This is encryption key
 * material: the sealed document a joining device downloads and opens with a
 * passphrase or recovery code (`doc/encryption.md`).
 *
 * [materialJson] is opaque in exactly the sense
 * [com.keepclone.backend.sync.SnapshotRow.contentJson] is: never parsed,
 * validated, indexed or logged. The server does not generate key material,
 * cannot read it, and must not grow an opinion about its shape -- the format
 * is versioned inside the document so clients can change it without a
 * migration here (`doc/adr/0020-key-management.md`).
 */
@Entity
@Table(name = "account_key_material")
class KeyMaterial(
    @Id
    @Column(name = "account_id")
    var accountId: UUID = UUID.randomUUID(),

    @Column(name = "material_json", nullable = false)
    var materialJson: String = "",
)
