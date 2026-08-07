package com.keepclone.backend.account

import org.springframework.boot.context.properties.ConfigurationProperties
import org.springframework.stereotype.Service

@ConfigurationProperties(prefix = "keepclone.account.registration")
data class RegistrationProperties(
    /**
     * Whether an unauthenticated caller may create an account.
     *
     * Open by default because the deployment target is a private network,
     * where reachability is the real gate
     * (`doc/adr/0004-registration-is-open.md`). A public deployment sets this
     * to false and hands out keys out of band; the client asks
     * `GET /server/info` which mode it is talking to.
     */
    val open: Boolean = true,
)

/**
 * Whether this server creates accounts for strangers, published so other
 * slices can ask without reading this one's configuration.
 *
 * It is what `server/` aggregates into `GET /server/info`, and the reason the
 * `keepclone.registration` binding stays internal to `account/`
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 */
@Service
class RegistrationPolicy(private val properties: RegistrationProperties) {

    fun isOpen(): Boolean = properties.open
}
