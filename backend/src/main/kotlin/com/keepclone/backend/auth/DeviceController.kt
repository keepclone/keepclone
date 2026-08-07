package com.keepclone.backend.auth

import com.keepclone.backend.auth.dto.DeviceResponse
import org.springframework.http.HttpStatus
import org.springframework.http.ResponseEntity
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.DeleteMapping
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RestController
import java.util.UUID

/**
 * Seeing and revoking the devices on an account.
 *
 * Half of what the user sees comes from here -- identity, when a device last
 * synced, which row is this one -- and the other half, the names, comes from
 * the account's encrypted `devices` record, joined on the client
 * (`doc/adr/0019-api-keys-not-passwords.md`).
 */
@RestController
@RequestMapping("/auth/devices")
class DeviceController(private val deviceService: DeviceService) {

    @GetMapping
    fun list(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
    ): List<DeviceResponse> =
        deviceService.list(caller.accountId).map {
            DeviceResponse(
                id = it.id,
                deviceId = it.deviceId,
                createdAt = it.createdAt,
                lastSeenAt = it.lastSeenAt,
                current = it.id == caller.deviceRowId,
            )
        }

    @DeleteMapping("/{deviceRowId}")
    fun revoke(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @PathVariable deviceRowId: UUID,
    ): ResponseEntity<Void> {
        val revoked = deviceService.revoke(deviceRowId, caller.accountId)
        val status = if (revoked) HttpStatus.NO_CONTENT else HttpStatus.NOT_FOUND
        return ResponseEntity.status(status).build()
    }
}
