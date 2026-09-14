package com.keepclone.backend.attachment

import org.springframework.boot.context.properties.ConfigurationProperties
import org.springframework.util.unit.DataSize

@ConfigurationProperties(prefix = "keepclone.attachment")
data class AttachmentProperties(
    /**
     * The largest blob this server stores, refused before anything is kept.
     *
     * A ceiling on one blob and deliberately not on an account: a total is a
     * separate refusal with a reason of its own, and it is
     * `keepclone.account.storage.default-bytes`
     * (`doc/adr/0035-an-accounts-storage-is-bounded.md`).
     *
     * It is also what bounds the cost `bytea` was chosen with open eyes: the
     * bytes pass through JVM heap in both directions, so the worst case is
     * this number times the uploads in flight.
     */
    val maxBlobSize: DataSize = DataSize.ofMegabytes(10),
)
