package com.keepclone.backend.server

import jakarta.servlet.FilterChain
import jakarta.servlet.http.HttpServletRequest
import jakarta.servlet.http.HttpServletResponse
import org.springframework.beans.factory.annotation.Qualifier
import org.springframework.stereotype.Component
import org.springframework.web.filter.OncePerRequestFilter
import org.springframework.web.servlet.HandlerExceptionResolver

/**
 * Refuses a client whose API contract this server no longer speaks
 * (`doc/adr/0029-api-version-negotiation.md` §2).
 *
 * It lives in this slice rather than in `config/` for the same reason
 * [com.keepclone.backend.auth.DeviceTokenAuthFilter] lives in `auth/`:
 * deciding what this server speaks *is* this slice's job, and the
 * composition root only decides where the filter sits in the chain
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 *
 * **It runs before authentication.** A client too old to be served must be
 * told that, not handed a 401 for a token the server was never going to
 * honour -- so the answer cannot depend on the security chain having run.
 *
 * **Three things are exempt**, all deliberately:
 *
 * - `/server/info`, because it carries the explanation. Enforcing the floor
 *   on the endpoint that names the floor would lock out exactly the client
 *   that needs to read it (ADR-0029 §3).
 * - `/actuator/health`, because a liveness probe is the operator's business
 *   and not a client's. Failing Docker's healthcheck over a client contract
 *   would take a correctly-running server out of rotation.
 * - [WebClientPaths], because a browser loading the client declares
 *   nothing: it is fetching the build that will go on to declare a version
 *   on every call it makes (`doc/adr/0037-web-is-a-supported-target.md`
 *   r4). The floor is a contract between this server and a *client*, and
 *   a page load is what happens before there is one.
 */
@Component
class ApiVersionFilter(
    private val policy: ApiVersionPolicy,
    /**
     * How a failure raised out here reaches
     * [com.keepclone.backend.config.ApiExceptionHandler].
     *
     * A servlet filter runs outside `DispatcherServlet`, so
     * `@RestControllerAdvice` never sees what it throws. Resolving through
     * this puts the failure back on the path every other one takes, which is
     * what keeps the `{"error": ...}` shape defined in one place instead of
     * hand-written JSON here.
     */
    @Qualifier("handlerExceptionResolver")
    private val exceptionResolver: HandlerExceptionResolver,
) : OncePerRequestFilter() {

    override fun shouldNotFilter(request: HttpServletRequest): Boolean =
        EXEMPT_PATHS.any { request.requestURI.startsWith(it) } ||
            WebClientPaths.covers(request.requestURI)

    override fun doFilterInternal(
        request: HttpServletRequest,
        response: HttpServletResponse,
        filterChain: FilterChain,
    ) {
        // A header that is not an integer reads as absent, and means the same
        // thing: whatever sent it is not a client this server can serve.
        val declared = request.getHeader(API_VERSION_HEADER)?.toIntOrNull()
        if (policy.isTooOld(declared)) {
            val failure = ApiVersionTooOldException(policy.floor, policy.current)
            exceptionResolver.resolveException(request, response, null, failure)
            return
        }
        filterChain.doFilter(request, response)
    }

    private companion object {
        /**
         * Prefixes, so `/actuator/health/readiness` is covered too. Nothing
         * else on this server starts with either.
         */
        val EXEMPT_PATHS = listOf("/server/info", "/actuator/health")
    }
}
