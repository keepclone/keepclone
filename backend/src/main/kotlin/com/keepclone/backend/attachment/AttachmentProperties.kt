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
     *
     * At most [HIGHEST_MAX_BLOB_SIZE], and not negative: the server does not
     * start with a cap it could not honour, so the operator reads why in the
     * log before any phone has a picture refused for it.
     */
    val maxBlobSize: DataSize = DataSize.ofMegabytes(10),
) {
    init {
        val honoured =
            !maxBlobSize.isNegative && maxBlobSize <= HIGHEST_MAX_BLOB_SIZE
        require(honoured) {
            "keepclone.attachment.max-blob-size may not be negative or above " +
                "${HIGHEST_MAX_BLOB_SIZE.toMegabytes()}MB, the largest blob " +
                "Postgres stores and hands back as one bytea value"
        }
    }

    companion object {
        /**
         * The largest per-blob cap a server can honour: 500 MiB.
         *
         * A blob is one `bytea` value
         * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §3), and
         * Postgres holds at most 1 GB in one value. A value read back in text
         * form takes two characters per byte, so past about 512 MiB a stored
         * blob could no longer be handed back. 500 MiB is the highest round
         * number under both.
         */
        val HIGHEST_MAX_BLOB_SIZE: DataSize = DataSize.ofMegabytes(500)
    }
}
