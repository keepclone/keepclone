package com.keepclone.backend.attachment

import com.keepclone.backend.account.AccountFullException
import com.keepclone.backend.account.AccountSequence
import com.keepclone.backend.account.StorageCeiling
import com.keepclone.backend.attachment.dto.ACCOUNT_SEQ_MOVED
import com.keepclone.backend.attachment.dto.BLOB_TOO_YOUNG
import com.keepclone.backend.attachment.dto.BlobPageDto
import com.keepclone.backend.attachment.dto.BlobSummaryDto
import com.keepclone.backend.attachment.dto.CIPHERTEXT_HASH_ALGORITHM
import com.keepclone.backend.attachment.dto.CIPHERTEXT_HASH_PATTERN
import com.keepclone.backend.attachment.dto.CollectBlobsRequest
import com.keepclone.backend.attachment.dto.CollectBlobsResponse
import com.keepclone.backend.attachment.dto.KeptBlobDto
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

/** An address this account does not hold. */
class BlobNotFoundException : RuntimeException("blob not found")

/**
 * A collection proposal computed from an account position the account has
 * since left behind.
 */
class AccountSeqMovedException : RuntimeException("account seq moved")

/** Where an upload ended up, and whether this call is what put it there. */
data class UploadOutcome(val blob: StoredBlobDto, val wasStored: Boolean)

/**
 * Stores an account's encrypted attachments, hands them back by address, and
 * removes the ones a device has shown are unreferenced.
 *
 * It never looks inside a blob. The only thing computed over the bytes is the
 * digest that checks the address they were sent to, which reads a checksum
 * rather than content -- nothing here parses, sniffs, transforms, compresses,
 * thumbnails, indexes or logs them
 * (`doc/adr/0001-server-never-reads-note-content.md`). Deciding which blobs
 * are still referenced is the client's, because only a client can read the
 * documents that reference them; this side executes and understands nothing
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
 */
@Service
class AttachmentService(
    private val blobs: BlobsRepository,
    private val accountSequence: AccountSequence,
    private val ceiling: StorageCeiling,
    private val transactions: TransactionOperations,
    private val properties: AttachmentProperties,
) {

    private val maxBlobBytes = properties.maxBlobSize.toBytes()
    private val hashShape = Regex(CIPHERTEXT_HASH_PATTERN)

    /**
     * Stores [body] under [ciphertextHash], or refreshes the blob already
     * there.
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
     * @throws BlobNotFoundException when this account holds no such address,
     *   which is what tells an uploading device to re-upload rather than to
     *   retry -- the residual race of
     *   `doc/adr/0014-attachments-as-content-addressed-blobs.md` heals through
     *   precisely this answer.
     */
    @Transactional(readOnly = true)
    fun download(caller: AuthenticatedDevice, ciphertextHash: String): ByteArray {
        requireWellFormed(ciphertextHash)
        return blobs.findBytes(caller.accountId, ciphertextHash)
            ?: throw BlobNotFoundException()
    }

    /**
     * A page of what the account is storing, as `(hash, size)` and never as
     * bytes.
     *
     * This is the stored set a collecting device subtracts its reference set
     * from, so it is walked in full by anything that collects -- which is why
     * neither this nor the statement under it ever names the `bytes` column.
     */
    @Transactional(readOnly = true)
    fun list(caller: AuthenticatedDevice, after: String?): BlobPageDto {
        after?.let(::requireWellFormed)
        val pageSize = properties.listPageSize
        val page = blobs.page(caller.accountId, after, pageSize)
        return BlobPageDto(
            blobs = page.map { BlobSummaryDto(it.ciphertextHash, it.sizeBytes) },
            // A full page may have more behind it; a short one is the end.
            nextAfter = page.lastOrNull()
                ?.takeIf { page.size == pageSize }
                ?.ciphertextHash,
        )
    }

    /**
     * Removes the proposed blobs the two server-side rails allow, and names
     * what it kept.
     *
     * The order inside the transaction is the mechanism:
     *
     * 1. **Rail 3** asks whether the account has allocated a sequence since
     *    the proposing device computed its reference set, *and holds the
     *    account against allocating one for the rest of this transaction*. A
     *    push landing in that gap carries references this proposal never saw,
     *    so the whole proposal goes rather than part of it.
     * 2. **Rail 4** is the age predicate inside the delete itself. A blob
     *    younger than the grace window survives, because an upload consumes
     *    no `seq` and rail 3 therefore cannot see a sibling that has stored a
     *    blob and not yet pushed the note referencing it.
     * 3. What is still there afterwards is what rail 4 kept, and it is read
     *    back rather than predicted -- so no timestamp is ever read out of the
     *    table and the two answers cannot disagree.
     *
     * @throws AccountSeqMovedException when the account moved, refusing every
     *   named blob rather than the ones a fresher view would have spared
     */
    @Transactional
    fun collect(
        caller: AuthenticatedDevice,
        request: CollectBlobsRequest,
    ): CollectBlobsResponse {
        request.ciphertextHashes.forEach(::requireWellFormed)
        val moved =
            accountSequence.hasAdvancedSince(caller.accountId, request.observedSeq)
        if (moved) throw AccountSeqMovedException()

        val proposed = request.ciphertextHashes.distinct()
        val collected = blobs.deleteOlderThan(
            accountId = caller.accountId,
            ciphertextHashes = proposed,
            graceSeconds = properties.collectionGracePeriod.toSeconds(),
        )
        val kept = blobs.existing(caller.accountId, proposed)

        return CollectBlobsResponse(
            collected = collected,
            kept = kept.map { KeptBlobDto(it, BLOB_TOO_YOUNG) },
        )
    }

    /**
     * Writes [bytes] under [ciphertextHash], asking for room only when the
     * account does not hold them already; true when this call inserted the
     * row.
     *
     * **A dedup hit is never refused.** It adds nothing to the figure, and
     * it is the upload a device repeats after a lost ack or when it attaches
     * an image the account already has -- refusing it on a full account
     * would hold a note back for bytes that are stored. It stays the one
     * statement it always was, unlocked.
     *
     * A new blob is checked and written in one short transaction, because the
     * check holds the account row until the row it allowed is committed: a
     * second upload racing for the last of the room waits there and then
     * finds it spent (`StorageCeiling.roomFor`). The body is already in hand,
     * so the connection is held for a lock, two sums and an insert, never for
     * the network.
     *
     * Whether the account holds the blob is read before the lock, which
     * leaves two narrow edges, both accepted. Two devices uploading the same
     * new blob at the last of the room can see the second refused though the
     * first stored it; its retry is a dedup hit. And a blob collected between
     * the hit and the upsert comes back uncounted -- it has to have aged past
     * the grace window and been proposed in that instant, and it re-adds the
     * bytes collection just freed, so the overshoot is at most one blob
     * another upload fitted into the same gap.
     */
    private fun store(
        accountId: UUID,
        ciphertextHash: String,
        bytes: ByteArray,
    ): Boolean {
        val held = blobs.existing(accountId, listOf(ciphertextHash))
        if (held.isNotEmpty()) {
            return blobs.upsert(accountId, ciphertextHash, bytes)
        }
        return checkNotNull(
            transactions.execute {
                ceiling.requireRoom(accountId, bytes.size.toLong())
                blobs.upsert(accountId, ciphertextHash, bytes)
            },
        )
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
        val bytes = body.readNBytes((maxBlobBytes + 1).toInt())
        if (bytes.size > maxBlobBytes) throw BlobTooLargeException()
        return bytes
    }

    private fun digestOf(bytes: ByteArray): String =
        MessageDigest.getInstance(CIPHERTEXT_HASH_ALGORITHM)
            .digest(bytes)
            .joinToString(separator = "") { "%02x".format(it) }
}
