package com.keepclone.backend.auth

import jakarta.servlet.FilterChain
import jakarta.servlet.http.HttpServletRequest
import jakarta.servlet.http.HttpServletResponse
import org.springframework.http.HttpHeaders
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken
import org.springframework.security.core.context.SecurityContextHolder
import org.springframework.stereotype.Component
import org.springframework.web.filter.OncePerRequestFilter

/**
 * Resolves `Authorization: Bearer <token>` into an [AuthenticatedDevice].
 *
 * It lives in this slice and not in `config/` because authenticating a device
 * *is* this slice's job; the composition root only decides where the filter
 * sits in the chain (`doc/adr/0025-backend-slices-own-their-tables.md`).
 *
 * An absent or unknown token leaves the context unauthenticated rather than
 * failing here, so the security chain decides what is public (server
 * discovery, account creation and enrolment) and what is not.
 *
 * Reading the header is all this class does. Recognising the credential --
 * and stamping the device's liveness while it is there -- belongs to
 * [DeviceService], which can be exercised without a servlet.
 */
@Component
class DeviceTokenAuthFilter(private val devices: DeviceService) : OncePerRequestFilter() {

    override fun doFilterInternal(
        request: HttpServletRequest,
        response: HttpServletResponse,
        filterChain: FilterChain,
    ) {
        val token = request.getHeader(HttpHeaders.AUTHORIZATION)
            ?.takeIf { it.startsWith(BEARER_PREFIX, ignoreCase = true) }
            ?.substring(BEARER_PREFIX.length)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        if (token != null && SecurityContextHolder.getContext().authentication == null) {
            devices.authenticate(token)?.let { device ->
                val principal = AuthenticatedDevice(
                    accountId = device.accountId,
                    deviceRowId = device.id,
                    deviceId = device.deviceId,
                )
                SecurityContextHolder.getContext().authentication =
                    UsernamePasswordAuthenticationToken(principal, null, emptyList())
            }
        }

        filterChain.doFilter(request, response)
    }

    private companion object {
        const val BEARER_PREFIX = "Bearer "
    }
}
