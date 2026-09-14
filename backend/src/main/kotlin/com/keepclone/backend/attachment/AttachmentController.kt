package com.keepclone.backend.attachment

import com.keepclone.backend.attachment.dto.StoredBlobDto
import com.keepclone.backend.auth.AuthenticatedDevice
import org.springframework.http.HttpStatus
import org.springframework.http.MediaType
import org.springframework.http.ResponseEntity
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.DeleteMapping
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.PutMapping
import org.springframework.web.bind.annotation.RequestHeader
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.ResponseStatus
import org.springframework.web.bind.annotation.RestController
import java.io.InputStream

/**
 * The account's attachment store: put a blob somewhere, get it back by
 * address, and delete it.
 *
 * `/attachment/...` mirrors the slice that owns the table, the way
 * `/auth/devices` and `/sync/push` do
 * (`doc/adr/0025-backend-slices-own-their-tables.md`). Every method takes the
 * account from the authenticated principal, so naming another account's hash
 * reaches nothing -- the address is scoped by account in the key itself.
 *
 * There is no listing. Nothing on either side works out which blobs are
 * unreferenced any more: a device that removes a picture or forgets a note
 * says which addresses go
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
 */
@RestController
@RequestMapping("/attachment")
class AttachmentController(private val attachments: AttachmentService) {

    /**
     * Stores a blob at the address the client names.
     *
     * A raw `octet-stream` body rather than base64 in JSON, which would cost a
     * third of every attachment on the wire and again in heap. It is bound as
     * an [InputStream] and not a `ByteArray` on purpose: a converter that has
     * already buffered the body has spent exactly what the size cap exists to
     * bound, so the ceiling is enforced by the read itself.
     *
     * **201 when this call stored the bytes, 200 when the account already had
     * them** -- a replayed upload after a lost ack, which writes nothing.
     * **410 `blob_deleted` when a device deleted the address**: the bytes
     * can only be the deleted ones, and storing them would bring back what
     * the user freed.
     */
    @PutMapping("/blobs/{ciphertextHash}")
    fun upload(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @PathVariable ciphertextHash: String,
        @RequestHeader(name = "Content-Length", required = false)
        declaredLength: Long?,
        body: InputStream,
    ): ResponseEntity<StoredBlobDto> {
        val outcome =
            attachments.upload(caller, ciphertextHash, declaredLength, body)
        val status = if (outcome.wasStored) HttpStatus.CREATED else HttpStatus.OK
        return ResponseEntity.status(status).body(outcome.blob)
    }

    /**
     * Returns a blob's bytes exactly as they were stored.
     *
     * The content type is the constant below and never anything derived from
     * the bytes: sniffing one would be this server reading content
     * (`doc/adr/0001-server-never-reads-note-content.md`), and what the
     * plaintext actually is sits on the note's own encrypted record
     * (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
     *
     * 404 `blob_not_found` for an address never stored, 410 `blob_deleted`
     * for one a device deleted.
     */
    @GetMapping(
        "/blobs/{ciphertextHash}",
        produces = [MediaType.APPLICATION_OCTET_STREAM_VALUE],
    )
    fun download(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @PathVariable ciphertextHash: String,
    ): ByteArray = attachments.download(caller, ciphertextHash)

    /**
     * Deletes the blob at an address, and keeps the address refused.
     *
     * **204 every time**: for a stored blob, for an address already deleted,
     * and for one never stored, which gets a marker too. A device that
     * forgets a note sends a delete for every picture it named, and so may
     * every other device that forgets the same note; there is nothing a
     * repeat could be told that the first answer did not say.
     *
     * One call per address, the shape `DELETE /sync/records/{id}` has. The
     * batch the collection sweep needed was for one compare-and-swap over
     * the whole proposal, and an act checks nothing it would have to share.
     */
    @DeleteMapping("/blobs/{ciphertextHash}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    fun delete(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @PathVariable ciphertextHash: String,
    ) = attachments.delete(caller, ciphertextHash)
}
