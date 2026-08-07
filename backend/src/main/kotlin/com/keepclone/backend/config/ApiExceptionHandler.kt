package com.keepclone.backend.config

import com.keepclone.backend.account.KeyMaterialMissingException
import com.keepclone.backend.auth.InvalidApiKeyException
import com.keepclone.backend.account.RegistrationClosedException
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
