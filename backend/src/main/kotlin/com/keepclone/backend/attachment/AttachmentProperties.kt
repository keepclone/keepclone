package com.keepclone.backend.attachment

import org.springframework.boot.context.properties.ConfigurationProperties
import org.springframework.util.unit.DataSize
import java.time.Duration

@ConfigurationProperties(prefix = "keepclone.attachment")
data class AttachmentProperties(
    /**
     * The largest blob this server stores, refused before anything is kept.
     *
     * A ceiling on one blob and deliberately not on an account: enforcing a
     * total is a separate concern with a refusal reason of its own, and the
     * figure it would enforce against is not built either
     * (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
     *
     * It is also what bounds the cost `bytea` was chosen with open eyes: the
     * bytes pass through JVM heap in both directions, so the worst case is
     * this number times the uploads in flight.
     */
    val maxBlobSize: DataSize = DataSize.ofMegabytes(10),

    /**
     * How young a blob has to be to survive a collection proposal naming it.
     *
     * The fourth rail. An upload consumes no `seq`, so the account-sequence
     * check cannot see one, and a sibling that has stored a blob and not yet
     * pushed the note referencing it would look like it holds an orphan. This
     * window is what covers that gap.
     *
     * Per deployment, because the right number is a property of how long a
     * device here stays offline between an upload and its push. Longer is
     * safer and reclaims later; the residual race beyond it heals by
     * re-upload rather than being prevented, which is why no value is wrong
     * enough to break anything.
     */
    val collectionGracePeriod: Duration = Duration.ofHours(1),

    /** Upper bound on how many blobs one listing page names. */
    val listPageSize: Int = 500,
)
