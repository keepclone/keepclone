package com.keepclone.backend.sync

import org.springframework.boot.context.properties.ConfigurationProperties
import java.time.Duration

@ConfigurationProperties(prefix = "keepclone.sync")
data class SyncProperties(
    val pullPageSize: Int = 500,
)

@ConfigurationProperties(prefix = "keepclone.device")
data class DeviceProperties(
    val lastSeenRefreshInterval: Duration = Duration.ofMinutes(5),

    /**
     * How long a device may stay silent before it is signed out.
     *
     * This is not only a security setting: a device that never reports back
     * would otherwise pin every tombstone on its account forever, since a
     * tombstone may only be dropped once all devices have pulled past it.
     */
    val inactiveAfter: Duration = Duration.ofDays(90),
)
