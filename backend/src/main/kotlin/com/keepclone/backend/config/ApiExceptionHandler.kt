package com.keepclone.backend.config

import com.keepclone.backend.account.AccountHasRecordsException
import com.keepclone.backend.account.KeyMaterialExistsException
import com.keepclone.backend.account.KeyMaterialMissingException
import com.keepclone.backend.auth.InvalidApiKeyException
import com.keepclone.backend.account.RegistrationClosedException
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
