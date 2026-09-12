package com.keepclone.backend.account

import org.springframework.boot.context.properties.ConfigurationProperties
import org.springframework.util.unit.DataSize

@ConfigurationProperties(prefix = "keepclone.account.storage")
data class AccountStorageProperties(
    /**
     * The most an account may store when nothing bounds that account in
     * particular, or its own limit has lapsed; null for no bound at all.
     *
     * Null by default, because the deployment target is a private network
     * where the operator and the user are one person and the disk is the
     * ceiling (`doc/adr/0035-an-accounts-storage-is-bounded.md`). A hosted
     * deployment sets this to zero and raises it per account.
     */
    val defaultBytes: DataSize? = null,
) {
    init {
        require(defaultBytes == null || !defaultBytes.isNegative) {
            "keepclone.account.storage.default-bytes may not be negative; " +
                "leave it unset for no bound"
        }
    }
}
