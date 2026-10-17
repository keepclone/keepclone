package com.keepclone.backend.sync

import com.keepclone.backend.auth.AuthenticatedDevice
import com.keepclone.backend.sync.dto.APPLIED_SEQ
import com.keepclone.backend.sync.dto.APPLIED_SEQ_INVALID
import com.keepclone.backend.sync.dto.FetchRecordsRequest
import com.keepclone.backend.sync.dto.LOG_ID_HEADER
import com.keepclone.backend.sync.dto.LOG_RESTARTED
import com.keepclone.backend.sync.dto.LOG_SEEN_HEADER
import com.keepclone.backend.sync.dto.LOG_SEEN_INVALID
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
import org.springframework.web.bind.annotation.RequestHeader
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RequestParam
import org.springframework.web.bind.annotation.RestController

/**
 * The log a sync call names: the identity its device holds, and the
 * highest position it has heard there, both as the headers carried them.
 */
data class NamedLog(val logId: String?, val seen: String?)

/**
 * A sync call whose `Keepclone-Log-Seen` is not a number of at least 0.
 */
class LogSeenInvalidException : RuntimeException("log seen invalid")

/**
 * The client's `SyncTransport`, plus the two purge calls that reclaim
 * storage.
 *
 * Every method takes the account from the authenticated principal, never
 * from the request, so a token is the only thing that decides whose data a
 * call can reach.
 *
 * **Every method checks the log first**, in a transaction of its own and
 * before the call's ([LogIdentityCheck]): a call naming a log the account
 * no longer reads, or a position the log never reached, is refused
 * `log_restarted` and nothing of it is carried out
 * (`doc/adr/0045-a-restored-log-is-found-by-its-identity.md`).
 */
@RestController
@RequestMapping("/sync")
class SyncController(
    private val syncService: SyncService,
    private val logCheck: LogIdentityCheck,
) {

    /**
     * Stores a batch and answers with what it refused.
     *
     * The one endpoint here that does **not** validate at the binding edge:
     * a push is atomic per record, so an invalid snapshot has to take its own
     * record down and leave the others stored, which `@Valid` cannot express
     * -- it refuses the whole request or nothing. The rules moved into
     * `SyncService.push` for that reason and are answered in the body
     * (`doc/adr/0028-outbox-gate.md`).
     *
     * A checkpoint's `pulled_through_seq` is a position its device read,
     * so the highest one is checked against the log as `Keepclone-Log-Seen`
     * is.
     */
    @PostMapping("/push")
    fun push(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestHeader(LOG_ID_HEADER, required = false) logId: String?,
        @RequestHeader(LOG_SEEN_HEADER, required = false) seen: String?,
        @RequestBody request: PushRequest,
    ): PushResponse {
        val pulledThrough =
            request.snapshots.mapNotNull { it.pulledThroughSeq }.maxOrNull()
        checkLog(caller, NamedLog(logId, seen), pulledThrough ?: 0)
        return syncService.push(caller, request)
    }

    /**
     * A page of the log, answered with the identity of the log it was read
     * from: what a device that holds none takes.
     */
    @PostMapping("/pull")
    fun pull(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestHeader(LOG_ID_HEADER, required = false) logId: String?,
        @RequestHeader(LOG_SEEN_HEADER, required = false) seen: String?,
        @RequestBody request: PullRequest,
    ): PullResponse {
        val cursor = request.cursor.value?.toLongOrNull() ?: 0L
        val checked = checkLog(caller, NamedLog(logId, seen), cursor)
        return syncService.pull(caller, request).copy(logId = checked)
    }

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
     * It is a position the device read, so it is checked against the log
     * as `Keepclone-Log-Seen` is: a delete never runs on a position from a
     * log the server lost.
     */
    @DeleteMapping("/records/{recordId}")
    fun purgeRecord(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestHeader(LOG_ID_HEADER, required = false) logId: String?,
        @RequestHeader(LOG_SEEN_HEADER, required = false) seen: String?,
        @PathVariable recordId: String,
        @RequestParam(APPLIED_SEQ, required = false) appliedSeq: String?,
    ): PurgeResponse {
        val applied = appliedSeqOf(appliedSeq)
        checkLog(caller, NamedLog(logId, seen), applied)
        return syncService.purgeRecord(caller, recordId, applied)
    }

    private fun appliedSeqOf(text: String?): Long =
        text?.toLongOrNull()?.takeIf { it >= 0 }
            ?: throw AppliedSeqInvalidException()

    /**
     * Fetches named records directly, so bootstrap can render before it has
     * decrypted the whole account.
     */
    @PostMapping("/records:fetch")
    fun fetchRecords(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestHeader(LOG_ID_HEADER, required = false) logId: String?,
        @RequestHeader(LOG_SEEN_HEADER, required = false) seen: String?,
        @Valid @RequestBody request: FetchRecordsRequest,
    ): PullResponse {
        checkLog(caller, NamedLog(logId, seen))
        return syncService.fetchRecords(caller, request)
    }

    @PostMapping("/snapshots:purge")
    fun purgeSnapshots(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestHeader(LOG_ID_HEADER, required = false) logId: String?,
        @RequestHeader(LOG_SEEN_HEADER, required = false) seen: String?,
        @Valid @RequestBody request: PurgeSnapshotsRequest,
    ): PurgeResponse {
        checkLog(caller, NamedLog(logId, seen))
        return syncService.purgeSnapshots(caller, request)
    }

    /**
     * The identity the call was checked against, or a refusal once the
     * check's own transaction has committed whatever it replaced. The
     * highest position is [position] or the header's, whichever is higher.
     */
    private fun checkLog(
        caller: AuthenticatedDevice,
        named: NamedLog,
        position: Long = 0,
    ): String {
        val highest = maxOf(seenOf(named.seen), position)
        val verdict = logCheck.verdict(caller.accountId, named.logId, highest)
        return when (verdict) {
            is LogVerdict.Current -> verdict.logId.toString()
            is LogVerdict.Restarted -> throw LogRestartedException(verdict.logId)
        }
    }

    private fun seenOf(text: String?): Long =
        if (text == null) {
            0
        } else {
            text.toLongOrNull()?.takeIf { it >= 0 }
                ?: throw LogSeenInvalidException()
        }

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

    @ExceptionHandler(LogSeenInvalidException::class)
    fun handleLogSeenInvalid(exception: LogSeenInvalidException) =
        refusal(HttpStatus.BAD_REQUEST, LOG_SEEN_INVALID)

    /**
     * A 409 a device tells apart from every other by its code, and answers
     * the same whichever call it refused: it takes `log_id`, reads the log
     * again from the start and puts back what it holds.
     */
    @ExceptionHandler(LogRestartedException::class)
    fun handleLogRestarted(exception: LogRestartedException) =
        ResponseEntity.status(HttpStatus.CONFLICT).body(
            mapOf(
                "error" to LOG_RESTARTED,
                "log_id" to exception.logId.toString(),
            ),
        )

    /** The `{"error": ...}` shape every refusal of the API carries. */
    private fun refusal(status: HttpStatus, code: String) =
        ResponseEntity.status(status).body(mapOf("error" to code))
}
