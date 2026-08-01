package com.keepclone.backend.auth.dto

import jakarta.validation.constraints.Email
import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.Size
import java.util.UUID

data class RegisterRequest(
    @field:Email @field:NotBlank @field:Size(max = 320) val email: String,
    @field:NotBlank @field:Size(min = 8, max = 200) val password: String,
)

data class RegisterResponse(
    val accountId: UUID,
    val email: String,
)

data class LoginRequest(
    @field:Email @field:NotBlank @field:Size(max = 320) val email: String,
    @field:NotBlank @field:Size(max = 200) val password: String,
    @field:NotBlank @field:Size(max = 64) val deviceId: String,
    @field:Size(max = 255) val deviceName: String? = null,
)

/**
 * The token has no expiry by design -- a device stays signed in until the user
 * revokes it, matching what people expect from a notes app.
 */
data class LoginResponse(
    val token: String,
    val accountId: UUID,
    val deviceId: String,
)
