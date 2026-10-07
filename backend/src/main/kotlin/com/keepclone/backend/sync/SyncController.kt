package com.keepclone.backend.sync

import com.keepclone.backend.auth.AuthenticatedDevice
import com.keepclone.backend.sync.dto.APPLIED_SEQ
import com.keepclone.backend.sync.dto.APPLIED_SEQ_INVALID
import com.keepclone.backend.sync.dto.FetchRecordsRequest
import com.keepclone.backend.sync.dto.PullRequest
import com.keepclone.backend.sync.dto.PullResponse
import com.keepclone.backend.sync.dto.PurgeResponse
import com.keepclone.backend.sync.dto.PurgeSnapshotsRequest
import com.keepclone.backend.sync.dto.PushRequest
import com.keepclone.backend.sync.dto.PushResponse
import com.keepclone.backend.sync.dto.RECORD_CHANGED
import jakarta.validation.Valid
import org.springframework.http.HttpStatus
import org.springframework.http.ResponseEntity
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.DeleteMapping
import org.springframework.web.bind.annotation.ExceptionHandler
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RequestParam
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
     * Purges a record a device deleted for good: a Delete forever, a trash
     * whose window ran out, an account record merged away.
     *
     * Deliberately server-side and atomic: the client decides *when*, but a
     * client crash partway through must not leave the note half-deleted.
     *
     * [appliedSeq] is the newest row of the record the device applied, and
     * is required: missing, not a number, or negative is a 400
     * `applied_seq_invalid`. A record holding a live row above it is a 409
     * `record_changed` and nothing is dropped (`SyncService.purgeRecord`).
     * Read as text so that each of those answers in the API's own
     * `{"error": ...}` shape rather than as the framework's binding error.
     */
    @DeleteMapping("/records/{recordId}")
    fun purgeRecord(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @PathVariable recordId: String,
        @RequestParam(APPLIED_SEQ, required = false) appliedSeq: String?,
    ): PurgeResponse =
        syncService.purgeRecord(caller, recordId, appliedSeqOf(appliedSeq))

    private fun appliedSeqOf(text: String?): Long =
        text?.toLongOrNull()?.takeIf { it >= 0 }
            ?: throw AppliedSeqInvalidException()

    /**
     * A 409 that means "this record changed after the deleting device
     * last applied it", which the device has to tell apart from any other
     * 409: the way on is to fetch the record back, never to send the
     * delete again.
     *
     * Mapped here rather than in `ApiExceptionHandler`: `config/`
     * importing this slice's exceptions would be the first arrow into
     * `sync/`, which nothing in the server may point into
     * (`doc/adr/0025-backend-slices-own-their-tables.md`).
     */
    @ExceptionHandler(RecordChangedException::class)
    fun handleRecordChanged(exception: RecordChangedException) =
        refusal(HttpStatus.CONFLICT, RECORD_CHANGED)

    @ExceptionHandler(AppliedSeqInvalidException::class)
    fun handleAppliedSeqInvalid(exception: AppliedSeqInvalidException) =
        refusal(HttpStatus.BAD_REQUEST, APPLIED_SEQ_INVALID)

    /** The `{"error": ...}` shape every refusal of the API carries. */
    private fun refusal(status: HttpStatus, code: String) =
        ResponseEntity.status(status).body(mapOf("error" to code))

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
