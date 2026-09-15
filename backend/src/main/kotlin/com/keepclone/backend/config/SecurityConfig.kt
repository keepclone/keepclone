package com.keepclone.backend.config

import com.keepclone.backend.auth.DeviceTokenAuthFilter
import com.keepclone.backend.server.ApiVersionFilter
import com.keepclone.backend.server.WebClientPaths
import org.springframework.context.annotation.Bean
import org.springframework.context.annotation.Configuration
import org.springframework.http.HttpMethod
import org.springframework.http.HttpStatus
import org.springframework.security.config.annotation.web.builders.HttpSecurity
import org.springframework.security.config.annotation.web.configuration.EnableWebSecurity
import org.springframework.security.config.http.SessionCreationPolicy
import org.springframework.security.web.SecurityFilterChain
import org.springframework.security.web.authentication.HttpStatusEntryPoint
import org.springframework.security.web.header.writers.CrossOriginEmbedderPolicyHeaderWriter.CrossOriginEmbedderPolicy
import org.springframework.security.web.header.writers.CrossOriginOpenerPolicyHeaderWriter.CrossOriginOpenerPolicy
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter

@Configuration
@EnableWebSecurity
class SecurityConfig {

    /**
     * A stateless, token-only chain: no sessions, no CSRF tokens, no login
     * form. The API is consumed exclusively by the Flutter client, which
     * carries a bearer token on every call, so the browser-oriented
     * defenses that ride on a cookie have nothing to defend here.
     *
     * The chain also hands a browser the client itself, which arrives with
     * no token and no version header and is permitted by name
     * ([WebClientPaths]). CORS stays disabled because that page is served
     * from this origin, which is the decision serving it was taken for
     * (`doc/adr/0037-web-is-a-supported-target.md` r4).
     */
    @Bean
    fun filterChain(
        http: HttpSecurity,
        deviceTokenAuthFilter: DeviceTokenAuthFilter,
        apiVersionFilter: ApiVersionFilter,
    ): SecurityFilterChain {
        http
            .csrf { it.disable() }
            .cors { it.disable() }
            .httpBasic { it.disable() }
            .formLogin { it.disable() }
            .sessionManagement { it.sessionCreationPolicy(SessionCreationPolicy.STATELESS) }
            .headers {
                // Cross-origin isolation, which is what lets the client's
                // database live in the origin private file system rather
                // than IndexedDB (`doc/adr/0037-web-is-a-supported-target.md`
                // r3). Every byte the page loads is served from here, and
                // require-corp allows a same-origin subresource without a
                // CORP header of its own, so isolation costs the app
                // nothing. They land on API responses too, where they mean
                // nothing and cost nothing; a second filter to scope them to
                // the client's files would be machinery for no gain.
                it.crossOriginOpenerPolicy { policy ->
                    policy.policy(CrossOriginOpenerPolicy.SAME_ORIGIN)
                }
                it.crossOriginEmbedderPolicy { policy ->
                    policy.policy(CrossOriginEmbedderPolicy.REQUIRE_CORP)
                }
            }
            .authorizeHttpRequests {
                // The web client itself, which a browser fetches before it
                // has a token and before anything declares an API version
                // (ADR-0037 r4). One list, read here and by the version
                // filter. HEAD as well as GET: it is the same read with the
                // body dropped, and it is what anything checking these
                // files from outside a browser asks with.
                it.requestMatchers(HttpMethod.GET, *WebClientPaths.patterns)
                    .permitAll()
                it.requestMatchers(HttpMethod.HEAD, *WebClientPaths.patterns)
                    .permitAll()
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
}
