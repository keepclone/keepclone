package com.keepclone.backend.attachment

import com.keepclone.backend.account.AccountFullException
import com.keepclone.backend.account.StorageCeiling
import com.keepclone.backend.attachment.dto.CIPHERTEXT_HASH_ALGORITHM
import com.keepclone.backend.attachment.dto.CIPHERTEXT_HASH_PATTERN
import com.keepclone.backend.attachment.dto.StoredBlobDto
import com.keepclone.backend.auth.AuthenticatedDevice
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import org.springframework.transaction.support.TransactionOperations
import java.io.InputStream
import java.security.MessageDigest
import java.util.UUID

/** A blob address that is not a lowercase SHA-256 in hex. */
class BlobHashMalformedException : RuntimeException("hash malformed")

/** Bytes that hash to something other than the address they were sent to. */
class BlobHashMismatchException : RuntimeException("hash mismatch")

/** An upload past the per-blob ceiling, refused before anything is stored. */
class BlobTooLargeException : RuntimeException("blob too large")

/** An address this account never stored anything at. */
class BlobNotFoundException : RuntimeException("blob not found")

/** An address a device deleted, which takes no bytes and gives none back. */
class BlobDeletedException : RuntimeException("blob deleted")

/** Where an upload ended up, and whether this call is what put it there. */
data class UploadOutcome(val blob: StoredBlobDto, val wasStored: Boolean)

/**
 * Stores an account's encrypted attachments, hands them back by address, and
 * deletes the ones a device says go.
 *
 * It never looks inside a blob. The only thing computed over the bytes is the
 * digest that checks the address they were sent to, which reads a checksum
 * rather than content -- nothing here parses, sniffs, transforms, compresses,
 * thumbnails, indexes or logs them
 * (`doc/adr/0001-server-never-reads-note-content.md`). Which blobs go is the
 * client's to say, because only a client can read the documents that name
 * them; this side executes the delete and understands nothing
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
 */
@Service
class AttachmentService(
    private val blobs: BlobsRepository,
    private val ceiling: StorageCeiling,
    private val transactions: TransactionOperations,
    properties: AttachmentProperties,
) {

    private val maxBlobBytes = properties.maxBlobSize.toBytes()

    /**
     * How many bytes [readCapped] asks for: one past the cap.
     *
     * Exact, so a cap that did not fit an `Int` would stop the server
     * starting rather than wrap into a count that reads the wrong number of
     * bytes. [AttachmentProperties] bounds the cap well under that already.
     */
    private val readLimit = Math.toIntExact(maxBlobBytes + 1)
    private val hashShape = Regex(CIPHERTEXT_HASH_PATTERN)

    /**
     * Stores [body] under [ciphertextHash], or answers that the account
     * already holds it.
     *
     * The client names the address and this verifies it, which is what makes
     * the call idempotent by construction: a PUT to a known URL can be
     * repeated after a lost ack without a second row or a second identity.
     * The client knows the hash before it uploads either way -- it is what the
     * note record points at
     * (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
     *
     * **The cap is enforced by the read, not by the declared length.**
     * [declaredLength] is a cheap first refusal for the honest client, and a
     * client that sends a wrong length or a chunked body with none must still
     * be refused with nothing stored -- so the stream is read one byte past
     * the ceiling and refused there, rather than bound into a `ByteArray` that
     * has already spent the memory the cap exists to bound.
     *
     * Deliberately not `@Transactional`: the body is read off the socket
     * before anything is written, and holding a pooled connection open across
     * that read would tie a database resource to how fast a phone's uplink is.
     * Only what follows the read touches the database, and [store] says how
     * little of that is a transaction.
     *
     * @throws BlobHashMalformedException when the address is not a hash
     * @throws BlobTooLargeException when the body exceeds the per-blob cap
     * @throws BlobHashMismatchException when the bytes hash to something else
     * @throws BlobDeletedException when a device deleted this address
     * @throws AccountFullException when the blob is new to the account and
     *   the account has no room for it
     */
    fun upload(
        caller: AuthenticatedDevice,
        ciphertextHash: String,
        declaredLength: Long?,
        body: InputStream,
    ): UploadOutcome {
        requireWellFormed(ciphertextHash)
        if (declaredLength != null && declaredLength > maxBlobBytes) {
            throw BlobTooLargeException()
        }

        val bytes = readCapped(body)
        if (digestOf(bytes) != ciphertextHash) throw BlobHashMismatchException()

        val stored = store(caller.accountId, ciphertextHash, bytes)
        return UploadOutcome(
            blob = StoredBlobDto(
                ciphertextHash = ciphertextHash,
                sizeBytes = bytes.size,
            ),
            wasStored = stored,
        )
    }

    /**
     * The bytes stored under [ciphertextHash], exactly as they arrived.
     *
     * @throws BlobNotFoundException when this account never stored anything
     *   at the address, which tells a device the bytes may still be on their
     *   way
     * @throws BlobDeletedException when a device deleted the address, which
     *   tells a device to stop asking
     */
    @Transactional(readOnly = true)
    fun download(caller: AuthenticatedDevice, ciphertextHash: String): ByteArray {
        requireWellFormed(ciphertextHash)
        return when (val found = blobs.find(caller.accountId, ciphertextHash)) {
            null -> throw BlobNotFoundException()
            FoundBlob.Deleted -> throw BlobDeletedException()
            is FoundBlob.Stored -> found.bytes
        }
    }

    /**
     * Deletes the blob at [ciphertextHash], leaving a marker that refuses it
     * from now on.
     *
     * Answers the same for a stored blob, a marker and an address never
     * stored, so every device that forgets a note may send the same deletes
     * and a repeat after a lost ack is harmless. An address never stored gets
     * a marker too: the bytes of a picture removed while its upload was
     * still out are exactly what must not land there afterwards.
     *
     * **It never asks [StorageCeiling].** A delete adds no bytes, and it is
     * how a full account gets room back; a ceiling that could refuse it
     * would leave that account no exit
     * (`doc/adr/0035-an-accounts-storage-is-bounded.md` §4). It takes no
     * lock on the account row either, so it never waits behind an upload
     * asking for room.
     *
     * @throws BlobHashMalformedException when the address is not a hash
     */
    fun delete(caller: AuthenticatedDevice, ciphertextHash: String) {
        requireWellFormed(ciphertextHash)
        blobs.markDeleted(caller.accountId, ciphertextHash)
    }

    /**
     * Writes [bytes] under [ciphertextHash], asking for room only when the
     * address is free; true when this call inserted the row.
     *
     * **A blob the account holds is never refused, and never written.** It
     * adds nothing to the figure, and it is the upload a device repeats after
     * a lost ack -- refusing it on a full account would hold back bytes that
     * are stored. **A marker is refused before the ceiling is asked**, since
     * no amount of room would let those bytes in.
     *
     * A new blob is checked and written in one short transaction, because the
     * check holds the account row until the row it allowed is committed: a
     * second upload racing for the last of the room waits there and then
     * finds it spent (`StorageCeiling.roomFor`). The body is already in hand,
     * so the connection is held for a lock, two sums and an insert, never for
     * the network.
     *
     * Where the address stands is read before the lock, which leaves three
     * narrow edges, all accepted. Two devices uploading the same new blob at
     * the last of the room can see the second refused though the first
     * stored it; its retry finds the blob held. A delete landing between that
     * read and the insert makes the insert conflict, and the upload is
     * refused as deleted all the same. And a delete landing after a read
     * that found the blob held answers the upload with a 200 for bytes that
     * are already gone -- which only a device that has not heard of the
     * delete can be sending, and its next download says so.
     */
    private fun store(
        accountId: UUID,
        ciphertextHash: String,
        bytes: ByteArray,
    ): Boolean {
        val written = when (blobs.stateOf(accountId, ciphertextHash)) {
            BlobState.STORED -> BlobInsert.ALREADY_STORED
            BlobState.DELETED -> BlobInsert.DELETED
            null -> checkNotNull(
                transactions.execute {
                    ceiling.requireRoom(accountId, bytes.size.toLong())
                    blobs.insert(accountId, ciphertextHash, bytes)
                },
            )
        }
        if (written == BlobInsert.DELETED) throw BlobDeletedException()
        return written == BlobInsert.INSERTED
    }

    private fun requireWellFormed(ciphertextHash: String) {
        if (!hashShape.matches(ciphertextHash)) throw BlobHashMalformedException()
    }

    /**
     * Reads at most one byte past the ceiling, and refuses there.
     *
     * The extra byte is what tells a body exactly at the cap apart from one
     * over it, and stopping at that point is what makes "an oversized upload
     * stores nothing" a property of the read rather than a promise about the
     * `Content-Length` a client chose to send.
     */
    private fun readCapped(body: InputStream): ByteArray {
        val bytes = body.readNBytes(readLimit)
        if (bytes.size > maxBlobBytes) throw BlobTooLargeException()
        return bytes
    }

    private fun digestOf(bytes: ByteArray): String =
        MessageDigest.getInstance(CIPHERTEXT_HASH_ALGORITHM)
            .digest(bytes)
            .joinToString(separator = "") { "%02x".format(it) }
}
