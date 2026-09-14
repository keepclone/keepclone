package com.keepclone.backend.config

import com.keepclone.backend.account.ACCOUNT_FULL
import com.keepclone.backend.account.AccountFullException
import com.keepclone.backend.account.AccountHasRecordsException
import com.keepclone.backend.account.KeyMaterialExistsException
import com.keepclone.backend.account.KeyMaterialMissingException
import com.keepclone.backend.account.RegistrationClosedException
import com.keepclone.backend.attachment.BlobDeletedException
import com.keepclone.backend.attachment.BlobHashMalformedException
import com.keepclone.backend.attachment.BlobHashMismatchException
import com.keepclone.backend.attachment.BlobNotFoundException
import com.keepclone.backend.attachment.BlobTooLargeException
import com.keepclone.backend.attachment.dto.BLOB_DELETED
import com.keepclone.backend.attachment.dto.BLOB_HASH_MALFORMED
import com.keepclone.backend.attachment.dto.BLOB_HASH_MISMATCH
import com.keepclone.backend.attachment.dto.BLOB_NOT_FOUND
import com.keepclone.backend.attachment.dto.BLOB_TOO_LARGE
import com.keepclone.backend.auth.InvalidApiKeyException
import com.keepclone.backend.server.ApiVersionTooOldException
import com.keepclone.backend.server.dto.ApiVersionErrorResponse
import org.springframework.http.HttpStatus
import org.springframework.http.ResponseEntity
import org.springframework.web.bind.MethodArgumentNotValidException
import org.springframework.web.bind.annotation.ExceptionHandler
import org.springframework.web.bind.annotation.RestControllerAdvice

/**
 * Maps the API's failure modes onto a single `{"error": "..."}` body so the
 * Flutter client has one shape to parse regardless of what went wrong.
 */
@RestControllerAdvice
class ApiExceptionHandler {

    @ExceptionHandler(InvalidApiKeyException::class)
    fun handleInvalidApiKey(exception: InvalidApiKeyException) =
        error(HttpStatus.UNAUTHORIZED, "invalid_api_key")

    @ExceptionHandler(RegistrationClosedException::class)
    fun handleRegistrationClosed(exception: RegistrationClosedException) =
        error(HttpStatus.FORBIDDEN, "registration_closed")

    /**
     * A 404 that means "this account has no keys yet", which a client has to
     * tell apart from a wrong URL -- so it carries the code rather than an
     * empty body.
     */
    @ExceptionHandler(KeyMaterialMissingException::class)
    fun handleMissingKeyMaterial(exception: KeyMaterialMissingException) =
        error(HttpStatus.NOT_FOUND, "no_key_material")

    /**
     * A 409 that means "another device adopted this account first". The
     * caller has to tell it apart from a refused write, because the way out
     * is to read what is there and open it -- never to write again.
     */
    @ExceptionHandler(KeyMaterialExistsException::class)
    fun handleKeyMaterialExists(exception: KeyMaterialExistsException) =
        error(HttpStatus.CONFLICT, "key_material_exists")

    /**
     * A 409 that means "this account has written, so it cannot be adopted".
     * The caller has to tell it apart from a lost adoption race: there is no
     * material to read and open, and the only way on is for a device that
     * still holds this account's keyring to put it back.
     */
    @ExceptionHandler(AccountHasRecordsException::class)
    fun handleAccountHasRecords(exception: AccountHasRecordsException) =
        error(HttpStatus.CONFLICT, "account_has_records")

    /**
     * The one failure whose body carries more than a code: a client below the
     * floor has to be told what it must reach, and what this server speaks,
     * or it can only say "something went wrong"
     * (`doc/adr/0029-api-version-negotiation.md` §2).
     *
     * Raised by a servlet filter rather than by a controller, which is why
     * `ApiVersionFilter` resolves it through `HandlerExceptionResolver` --
     * without that it would never reach this class.
     */
    @ExceptionHandler(ApiVersionTooOldException::class)
    fun handleApiVersionTooOld(exception: ApiVersionTooOldException) =
        ResponseEntity.status(HttpStatus.UPGRADE_REQUIRED).body(
            ApiVersionErrorResponse(
                apiVersion = exception.current,
                minApiVersion = exception.floor,
            )
        )

    /**
     * An address that is not a hash at all, refused before anything is read or
     * looked up. It is the blob store's `record_id_malformed`: a shape rule,
     * not a claim about what the account holds.
     */
    @ExceptionHandler(BlobHashMalformedException::class)
    fun handleBlobHashMalformed(exception: BlobHashMalformedException) =
        error(HttpStatus.BAD_REQUEST, BLOB_HASH_MALFORMED)

    /**
     * Bytes that hash to something other than the address they were sent to.
     * A 400 rather than a 409: the request disagrees with itself, and no
     * state on this server would make it succeed.
     */
    @ExceptionHandler(BlobHashMismatchException::class)
    fun handleBlobHashMismatch(exception: BlobHashMismatchException) =
        error(HttpStatus.BAD_REQUEST, BLOB_HASH_MISMATCH)

    @ExceptionHandler(BlobTooLargeException::class)
    fun handleBlobTooLarge(exception: BlobTooLargeException) =
        error(HttpStatus.PAYLOAD_TOO_LARGE, BLOB_TOO_LARGE)

    /**
     * A 507 that means "this account is full", which a client has to tell
     * apart from a 413: that one says these bytes will never be accepted,
     * and this one says the same bytes are accepted the moment the account
     * frees room (`doc/adr/0035-an-accounts-storage-is-bounded.md`). Only an
     * upload answers with it; a push names the same code per record, inside
     * a 200.
     */
    @ExceptionHandler(AccountFullException::class)
    fun handleAccountFull(exception: AccountFullException) =
        error(HttpStatus.INSUFFICIENT_STORAGE, ACCOUNT_FULL)

    /**
     * A 404 that means "this account never stored anything here", which a
     * client has to tell apart from a wrong URL -- and from a deleted blob --
     * so it carries the code rather than an empty body.
     */
    @ExceptionHandler(BlobNotFoundException::class)
    fun handleBlobNotFound(exception: BlobNotFoundException) =
        error(HttpStatus.NOT_FOUND, BLOB_NOT_FOUND)

    /**
     * A 410 that means "a device deleted this blob", on a download and on an
     * upload alike.
     *
     * Not a 404, because the two tell a device opposite things. An address
     * never stored may still receive its bytes -- a sibling's upload can be
     * on its way -- so the device asks again later. A deleted address never
     * will, since the marker refuses the bytes, so the device stops asking
     * and draws the note without the picture
     * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
     */
    @ExceptionHandler(BlobDeletedException::class)
    fun handleBlobDeleted(exception: BlobDeletedException) =
        error(HttpStatus.GONE, BLOB_DELETED)

    @ExceptionHandler(MethodArgumentNotValidException::class)
    fun handleValidation(exception: MethodArgumentNotValidException): ResponseEntity<Map<String, String>> {
        val detail = exception.bindingResult.fieldErrors
            .joinToString(separator = ", ") { "${it.field}: ${it.defaultMessage}" }
            .ifEmpty { "request is not valid" }
        return error(HttpStatus.BAD_REQUEST, detail)
    }

    private fun error(status: HttpStatus, message: String) =
        ResponseEntity.status(status).body(mapOf("error" to message))
}
