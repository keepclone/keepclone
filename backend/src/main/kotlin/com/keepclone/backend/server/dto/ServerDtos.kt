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
    val service: String = "keepclone",
)
