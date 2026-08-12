package com.keepclone.backend.sync

import com.keepclone.backend.auth.AuthenticatedDevice
import com.keepclone.backend.sync.dto.FetchRecordsRequest
import com.keepclone.backend.sync.dto.PullRequest
import com.keepclone.backend.sync.dto.PullResponse
import com.keepclone.backend.sync.dto.PurgeResponse
import com.keepclone.backend.sync.dto.PurgeSnapshotsRequest
import com.keepclone.backend.sync.dto.PushRequest
import com.keepclone.backend.sync.dto.PushResponse
import jakarta.validation.Valid
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.DeleteMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RestController

/**
 * The client's `SyncTransport`, plus the two purge calls that reclaim
 * storage.
 *
 * Every method takes the account from the authenticated principal, never
 * from the request, so a token is the only thing that decides whose data a
 * call can reach.
 */
@RestController
@RequestMapping("/sync")
class SyncController(private val syncService: SyncService) {

    /**
     * Stores a batch and answers with what it refused.
     *
     * The one endpoint here that does **not** validate at the binding edge:
     * a push is atomic per record, so an invalid snapshot has to take its own
     * record down and leave the others stored, which `@Valid` cannot express
     * -- it refuses the whole request or nothing. The rules moved into
     * `SyncService.push` for that reason and are answered in the body
     * (`doc/adr/0028-outbox-gate.md`).
     */
    @PostMapping("/push")
    fun push(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestBody request: PushRequest,
    ): PushResponse = syncService.push(caller, request)

    @PostMapping("/pull")
    fun pull(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestBody request: PullRequest,
    ): PullResponse = syncService.pull(caller, request)

    /**
     * Purges a note once the client has observed its trash period elapse.
     *
     * Deliberately server-side and atomic: the client decides *when*, but a
     * client crash partway through must not leave the note half-deleted.
     */
    @DeleteMapping("/records/{recordId}")
    fun purgeRecord(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @PathVariable recordId: String,
    ): PurgeResponse = syncService.purgeRecord(caller, recordId)

    /**
     * Fetches named records directly, so bootstrap can render before it has
     * decrypted the whole account.
     */
    @PostMapping("/records:fetch")
    fun fetchRecords(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: FetchRecordsRequest,
    ): PullResponse = syncService.fetchRecords(caller, request)

    @PostMapping("/snapshots:purge")
    fun purgeSnapshots(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: PurgeSnapshotsRequest,
    ): PurgeResponse = syncService.purgeSnapshots(caller, request)
}
