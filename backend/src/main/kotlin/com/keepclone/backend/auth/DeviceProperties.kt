package com.keepclone.backend.auth

import org.springframework.boot.context.properties.ConfigurationProperties
import java.time.Duration

@ConfigurationProperties(prefix = "keepclone.auth.device")
data class DeviceProperties(
    /**
     * How stale `last_seen_at` may get before an authenticated request
     * refreshes it. The client polls every five seconds and nothing needs
     * that resolution, so this is what keeps authentication a read.
     */
    val lastSeenRefreshInterval: Duration = Duration.ofMinutes(5),

    /**
     * How long a device may stay silent before it is signed out.
     *
     * Security is only half of why this exists. A device that never reports
     * back would otherwise pin every tombstone on its account forever, since
     * a tombstone may only be dropped once all devices have pulled past it --
     * so this number is also the upper bound on how long a deleted note's
     * headstone survives.
     */
    val inactiveAfter: Duration = Duration.ofDays(90),
)
