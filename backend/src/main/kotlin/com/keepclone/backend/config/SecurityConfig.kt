package com.keepclone.backend.config

import com.keepclone.backend.auth.DeviceTokenAuthFilter
import com.keepclone.backend.server.ApiVersionFilter
import org.springframework.context.annotation.Bean
import org.springframework.context.annotation.Configuration
import org.springframework.http.HttpHeaders
import org.springframework.http.HttpMethod
import org.springframework.http.HttpStatus
import org.springframework.security.config.annotation.web.builders.HttpSecurity
import org.springframework.security.config.annotation.web.configuration.EnableWebSecurity
import org.springframework.security.config.http.SessionCreationPolicy
import org.springframework.security.web.SecurityFilterChain
import org.springframework.security.web.authentication.HttpStatusEntryPoint
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter
import org.springframework.web.cors.CorsConfiguration
import org.springframework.web.cors.CorsConfigurationSource
import org.springframework.web.cors.UrlBasedCorsConfigurationSource
import java.time.Duration

@Configuration
@EnableWebSecurity
class SecurityConfig {

    /**
     * A stateless, token-only chain: no sessions, no CSRF tokens, no login
     * form. The API is consumed exclusively by the Flutter client, which
     * carries a bearer token on every call, so the browser-oriented
     * defenses that ride on a cookie have nothing to defend here.
     *
     * This server hands a browser nothing but its API: the app is a second
     * image on a second origin
     * (`doc/adr/0037-web-is-a-supported-target.md` r4), so the one
     * browser-oriented defense that is load-bearing here is CORS, and it
     * names exactly the origin the operator configured.
     */
    @Bean
    fun filterChain(
        http: HttpSecurity,
        deviceTokenAuthFilter: DeviceTokenAuthFilter,
        apiVersionFilter: ApiVersionFilter,
        corsConfigurationSource: CorsConfigurationSource,
    ): SecurityFilterChain {
        http
            .csrf { it.disable() }
            .cors { it.configurationSource(corsConfigurationSource) }
            .httpBasic { it.disable() }
            .formLogin { it.disable() }
            .sessionManagement { it.sessionCreationPolicy(SessionCreationPolicy.STATELESS) }
            .authorizeHttpRequests {
                // The only anonymous calls: discovering the server, creating
                // an account, and trading an API key for a token. Everything
                // else needs the token that comes out of the last one.
                it.requestMatchers(HttpMethod.GET, "/server/info").permitAll()
                it.requestMatchers(HttpMethod.POST, "/accounts", "/auth/enrol").permitAll()
                it.requestMatchers("/actuator/health", "/actuator/health/**").permitAll()
                it.anyRequest().authenticated()
            }
            .exceptionHandling {
                it.authenticationEntryPoint(HttpStatusEntryPoint(HttpStatus.UNAUTHORIZED))
            }
            .addFilterBefore(deviceTokenAuthFilter, UsernamePasswordAuthenticationFilter::class.java)
            // Before the token filter, and therefore before every
            // authorization rule: a client too old to be served is told so,
            // rather than handed a 401 for a token this server was never
            // going to honour (`doc/adr/0029-api-version-negotiation.md`).
            .addFilterBefore(apiVersionFilter, DeviceTokenAuthFilter::class.java)
        return http.build()
    }

    /**
     * Which cross-origin calls a browser may make, and from where.
     *
     * One origin, [WebOriginProperties.url], or none at all. The preflight
     * runs ahead of the version filter and the token filter both, which is
     * why it has to be told the headers they will go on to demand: an
     * `OPTIONS` carries neither, and a browser that is refused here never
     * sends the call that would have carried them.
     *
     * No credentials: this client authenticates with a bearer token it
     * holds itself, so there is no cookie for a foreign page to ride, and
     * nothing is exposed back — the client reads status codes and bodies
     * and no response header.
     *
     * The version header is spelled out rather than imported from
     * `server/`: what a browser may ask for is this chain's business, and
     * reaching into the slice that enforces the floor would be a
     * dependency taken for a string (`doc/adr/0025-...` and
     * `backend/doc/slices/config/meta.yml`). The two log headers every
     * sync call carries are spelled out for the same reason, and `sync/`
     * may not be pointed into at all.
     */
    @Bean
    fun corsConfigurationSource(
        properties: WebOriginProperties,
    ): CorsConfigurationSource {
        val source = UrlBasedCorsConfigurationSource()
        val origin = properties.url ?: return source
        val policy = CorsConfiguration().apply {
            allowedOrigins = listOf(origin)
            allowedMethods = listOf("GET", "POST", "PUT", "DELETE")
            allowedHeaders = listOf(
                HttpHeaders.AUTHORIZATION,
                HttpHeaders.CONTENT_TYPE,
                "Keepclone-Api-Version",
                "Keepclone-Log-Id",
                "Keepclone-Log-Seen",
            )
            allowCredentials = false
            maxAge = PREFLIGHT_MAX_AGE.toSeconds()
        }
        source.registerCorsConfiguration("/**", policy)
        return source
    }

    private companion object {
        /**
         * How long a browser may reuse one preflight answer. Long enough
         * that a sync poll every few seconds does not preflight again, and
         * short enough that changing the allowed origin takes effect within
         * a session.
         */
        val PREFLIGHT_MAX_AGE: Duration = Duration.ofMinutes(30)
    }
}
