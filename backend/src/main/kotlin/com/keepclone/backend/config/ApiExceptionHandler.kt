package com.keepclone.backend.config

import com.keepclone.backend.auth.EmailAlreadyRegisteredException
import com.keepclone.backend.auth.InvalidCredentialsException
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

    @ExceptionHandler(EmailAlreadyRegisteredException::class)
    fun handleEmailTaken(exception: EmailAlreadyRegisteredException) =
        error(HttpStatus.CONFLICT, "email_already_registered")

    @ExceptionHandler(InvalidCredentialsException::class)
    fun handleInvalidCredentials(exception: InvalidCredentialsException) =
        error(HttpStatus.UNAUTHORIZED, "invalid_credentials")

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
