package com.keepclone.backend.server.dto

/**
 * What an unauthenticated client may learn about a server.
 *
 * It exists so the app can confirm a URL points at a keepclone server before
 * anyone pastes a secret into it, and so it knows whether to offer "create an
 * account" ([registrationOpen]) or only "paste a key"
 * (`doc/adr/0019-api-keys-not-passwords.md`).
 */
data class ServerInfoResponse(
    val registrationOpen: Boolean,

    /** The client-server contract this server speaks. */
    val apiVersion: Int,

    /**
     * The oldest one it still answers.
     *
     * Published unauthenticated because this is where "this app is too old
     * for this server" has to be discoverable: before credentials, before
     * sync, from one cheap preflight rather than as a mid-sync surprise
     * (`doc/adr/0029-api-version-negotiation.md` §3).
     */
    val minApiVersion: Int,

    /**
     * The largest blob this server stores, in bytes, counted as sealed.
     *
     * Published so a client can refuse a picture over it before sealing
     * and uploading it: the upload's 413 is permanent, and a client that
     * only knew a number of its own would learn this server's by losing a
     * picture to it
     * (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
     */
    val maxBlobBytes: Long,

    val service: String = "keepclone",
)

/**
 * The 426 body a client below the floor gets back.
 *
 * A data class rather than the handler's usual map, because it has to carry
 * two numbers and Jackson's `SNAKE_CASE` strategy renames bean properties,
 * never map keys -- `minApiVersion` in a map would go out camelCase and
 * quietly break the wire convention.
 */
data class ApiVersionErrorResponse(
    val apiVersion: Int,
    val minApiVersion: Int,
    val error: String = "api_version_too_old",
)
