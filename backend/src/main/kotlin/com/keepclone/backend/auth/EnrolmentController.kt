package com.keepclone.backend.auth

import com.keepclone.backend.auth.dto.EnrolRequest
import com.keepclone.backend.auth.dto.EnrolResponse
import jakarta.validation.Valid
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RestController

/**
 * The one call in this slice that is deliberately anonymous: a device with no
 * token has nothing to authenticate with, which is what it is here to fix.
 *
 * Its siblings under `/auth` -- keys and devices -- require a token, so the
 * security chain matches these paths one by one rather than by prefix.
 */
@RestController
class EnrolmentController(private val enrolment: EnrolmentService) {

    /** Exchanges an API key for this device's bearer token. */
    @PostMapping("/auth/enrol")
    fun enrol(@Valid @RequestBody request: EnrolRequest): EnrolResponse {
        val result = enrolment.enrol(
            apiKey = request.apiKey,
            deviceId = request.deviceId,
        )
        return EnrolResponse(
            token = result.token,
            accountId = result.accountId,
            deviceId = result.deviceId,
        )
    }
}
