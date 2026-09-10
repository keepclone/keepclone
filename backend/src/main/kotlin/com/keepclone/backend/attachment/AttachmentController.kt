package com.keepclone.backend.attachment

import com.keepclone.backend.attachment.dto.BlobPageDto
import com.keepclone.backend.attachment.dto.CollectBlobsRequest
import com.keepclone.backend.attachment.dto.CollectBlobsResponse
import com.keepclone.backend.attachment.dto.StoredBlobDto
import com.keepclone.backend.auth.AuthenticatedDevice
import jakarta.validation.Valid
import org.springframework.http.HttpStatus
import org.springframework.http.MediaType
import org.springframework.http.ResponseEntity
import org.springframework.security.core.annotation.AuthenticationPrincipal
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.PutMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestHeader
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RequestParam
import org.springframework.web.bind.annotation.RestController
import java.io.InputStream

/**
 * The account's attachment store: put a blob somewhere, get it back by
 * address, list what is there, and propose what may go.
 *
 * `/attachment/...` mirrors the slice that owns the table, the way
 * `/auth/devices` and `/sync/push` do
 * (`doc/adr/0025-backend-slices-own-their-tables.md`). Every method takes the
 * account from the authenticated principal, so naming another account's hash
 * reaches nothing -- the address is scoped by account in the key itself.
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
     * them.** The second is the dedup hit -- the same image attached to a
     * second note, or a replayed upload after a lost ack -- and it is not a
     * no-op: it makes the blob young again, so the grace window protects it
     * from the collection sweep once more.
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
     * The account's stored set, `(hash, size)` a page at a time, resumed
     * strictly after [after].
     *
     * What a collecting device subtracts its reference set from. Listing
     * addresses and byte counts reads nothing
     * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r8), which is
     * what makes finding an orphan cost no blob bytes at all.
     */
    @GetMapping("/blobs")
    fun list(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @RequestParam(required = false) after: String?,
    ): BlobPageDto = attachments.list(caller, after)

    /**
     * Proposes blobs for collection against the account position the caller
     * observed.
     *
     * One proposal rather than a delete per hash, mirroring
     * `/sync/snapshots:purge`: one transaction, one compare-and-swap over the
     * account, and one answer describing what the sweep achieved. A **200**
     * carrying `kept`, because a blob the grace window spared is not a failed
     * request -- the same shape a partially refused push answers with.
     */
    @PostMapping("/blobs:collect")
    fun collect(
        @AuthenticationPrincipal caller: AuthenticatedDevice,
        @Valid @RequestBody request: CollectBlobsRequest,
    ): CollectBlobsResponse = attachments.collect(caller, request)
}
