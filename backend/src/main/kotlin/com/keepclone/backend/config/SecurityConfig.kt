package com.keepclone.backend.config

import com.keepclone.backend.auth.DeviceTokenAuthFilter
import org.springframework.context.annotation.Bean
import org.springframework.context.annotation.Configuration
import org.springframework.http.HttpMethod
import org.springframework.http.HttpStatus
import org.springframework.security.config.annotation.web.builders.HttpSecurity
import org.springframework.security.config.annotation.web.configuration.EnableWebSecurity
import org.springframework.security.config.http.SessionCreationPolicy
import org.springframework.security.web.SecurityFilterChain
import org.springframework.security.web.authentication.HttpStatusEntryPoint
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter

@Configuration
@EnableWebSecurity
class SecurityConfig {

    /**
     * A stateless, token-only chain: no sessions, no CSRF tokens, no login
     * form. The API is consumed exclusively by the Flutter client, which
     * carries a bearer token on every call, so browser-oriented defenses have
     * nothing to defend here.
     */
    @Bean
    fun filterChain(http: HttpSecurity, deviceTokenAuthFilter: DeviceTokenAuthFilter): SecurityFilterChain {
        http
            .csrf { it.disable() }
            .cors { it.disable() }
            .httpBasic { it.disable() }
            .formLogin { it.disable() }
            .sessionManagement { it.sessionCreationPolicy(SessionCreationPolicy.STATELESS) }
            .authorizeHttpRequests {
                // The only anonymous calls: discovering the server, creating
                // an account, and trading an API key for a token. Everything
                // else needs the token that comes out of the last one.
                it.requestMatchers(HttpMethod.GET, "/server-info").permitAll()
                it.requestMatchers(HttpMethod.POST, "/accounts", "/auth/enrol").permitAll()
                it.requestMatchers("/actuator/health", "/actuator/health/**").permitAll()
                it.anyRequest().authenticated()
            }
            .exceptionHandling {
                it.authenticationEntryPoint(HttpStatusEntryPoint(HttpStatus.UNAUTHORIZED))
            }
            .addFilterBefore(deviceTokenAuthFilter, UsernamePasswordAuthenticationFilter::class.java)
        return http.build()
    }
}
