package com.keepclone.backend.server

import org.springframework.boot.context.properties.ConfigurationProperties
import org.springframework.stereotype.Service

/**
 * The client-server contract this build speaks: endpoints, DTOs, the record
 * row shape, cursor semantics (`doc/adr/0029-api-version-negotiation.md`).
 *
 * Bumped only by a breaking change to that contract. A new optional field or
 * a new endpoint is additive and leaves it alone.
 *
 * Not to be confused with the payload format generation
 * (`doc/adr/0026-payload-format-versioning.md`), which is a contract between
 * clients, lives inside the ciphertext, and is none of this server's business.
 */
const val API_VERSION = 1

/** The header every request declares its [API_VERSION] in. */
const val API_VERSION_HEADER = "Keepclone-Api-Version"

@ConfigurationProperties(prefix = "keepclone.server.api")
data class ApiVersionProperties(
    /**
     * The oldest client contract this server still answers.
     *
     * The operator's lever, and the only way to retire a catastrophically
     * broken client build without touching devices: raising it makes every
     * client below it fail fast with 426 instead of failing strangely
     * mid-sync. 1 by default, which accepts every build that declares a
     * version at all.
     */
    val minVersion: Int = 1,
)

/**
 * Which client contracts this server speaks, published so other parts can ask
 * without reading this one's configuration.
 *
 * It is what `server/` aggregates into `GET /server/info` and what
 * [ApiVersionFilter] enforces, which is the reason the
 * `keepclone.server.api` binding stays internal to this file
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 */
@Service
class ApiVersionPolicy(private val properties: ApiVersionProperties) {

    /** What this build speaks. */
    val current: Int = API_VERSION

    /** The oldest client it still answers. */
    val floor: Int get() = properties.minVersion

    /**
     * Whether a client declaring [version] is too old to be served.
     *
     * A null [version] is a client that predates the header, which is below
     * every floor by definition (`doc/adr/0029-api-version-negotiation.md`
     * §2) -- there is no build carrying an older contract that could have
     * declared one.
     */
    fun isTooOld(version: Int?): Boolean = version == null || version < floor
}

/**
 * A client below [floor] asked for something.
 *
 * Carries both numbers because the client cannot act on either alone: the
 * floor says what it must reach and [current] says what this server itself
 * speaks, which is what tells a user "update the app" apart from "this
 * server is ahead of every build there is".
 */
class ApiVersionTooOldException(val floor: Int, val current: Int) :
    RuntimeException("client api version is below $floor")
