package com.keepclone.backend.auth

import org.slf4j.LoggerFactory
import org.springframework.scheduling.annotation.Scheduled
import org.springframework.stereotype.Component

/**
 * Gives up on devices that have stopped reporting.
 *
 * This used to run inside sync's maintenance pass, immediately before
 * tombstone collection, because collection cannot terminate while a device
 * that is never coming back still pins tombstones. Signing out is a
 * credential decision, so it lives here now
 * (`doc/adr/0025-backend-slices-own-their-tables.md`), and the ordering that
 * used to be a guarantee is now only a default: this runs half an hour before
 * sync's pass, and if it ever did not, a late sign-out would cost one more
 * pass and nothing else.
 *
 * Daily is frequent enough. Nothing here is required for correctness.
 */
@Component
class InactiveDeviceSignOut(private val devices: DeviceService) {

    private val logger = LoggerFactory.getLogger(InactiveDeviceSignOut::class.java)

    @Scheduled(cron = "\${keepclone.auth.device.sign-out-cron:0 30 3 * * *}")
    fun run() {
        val signedOut = devices.signOutInactive()
        if (signedOut > 0) logger.info("signed out {} inactive device(s)", signedOut)
    }
}
