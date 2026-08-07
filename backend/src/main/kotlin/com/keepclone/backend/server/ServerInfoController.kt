package com.keepclone.backend.server

import com.keepclone.backend.account.RegistrationPolicy
import com.keepclone.backend.server.dto.ServerInfoResponse
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.RestController

/**
 * What this server will tell a stranger about itself.
 *
 * Its own slice rather than part of `account/` or `config/`: the answer is
 * assembled from what each domain chooses to publish, and `config/` is the
 * composition root, which is deliberately kept free of wire contracts
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 *
 * Two facts in one round trip, deliberately: the client calls this before
 * anyone pastes a key, and it needs both to decide what to render -- so a typo
 * in the server address fails as "that is not a keepclone server" rather than
 * as a rejected credential.
 */
@RestController
class ServerInfoController(private val registration: RegistrationPolicy) {

    @GetMapping("/server/info")
    fun serverInfo() = ServerInfoResponse(registrationOpen = registration.isOpen())
}
