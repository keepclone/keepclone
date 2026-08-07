package com.keepclone.backend.auth

import java.util.UUID

/**
 * The authenticated caller, resolved from its bearer token.
 *
 * Every sync query scopes itself to [accountId] from here and never to
 * anything in a request body, so a client cannot address another account's
 * data by asking for it.
 *
 * Neither identifier influences what `pull` returns -- echo suppression moved
 * to the client. [deviceRowId] is what sync keys its own cursor on, which is
 * what drives tombstone collection; [deviceId] is the client's own name for
 * the installation, and only the devices list uses it.
 */
data class AuthenticatedDevice(
    val accountId: UUID,
    val deviceRowId: UUID,
    val deviceId: String,
)
