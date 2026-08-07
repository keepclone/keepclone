package com.keepclone.backend.sync

import org.springframework.boot.context.properties.ConfigurationProperties
import java.time.Duration

@ConfigurationProperties(prefix = "keepclone.sync")
data class SyncProperties(
    val pullPageSize: Int = 500,

    /**
     * How many rows the maintenance pass handles per round trip.
     *
     * It bounds memory and, because every batch is one statement, it also
     * bounds how long any single lock is held. Raising it makes the pass
     * faster and its footprint larger; nothing about correctness moves.
     */
    val maintenanceBatchSize: Int = 500,

    /**
     * How far back before the recorded watermark the pass looks for newly
     * enrolled devices.
     *
     * A device's `created_at` is stamped when the row is constructed, not
     * when it commits, so a row can appear in the table bearing a timestamp
     * that an earlier pass has already swept past. Re-asking over an
     * overlapping window is what stops that device being skipped for good,
     * and it is nearly free -- seeding does nothing on conflict.
     */
    val seedWindowOverlap: Duration = Duration.ofHours(1),
)
