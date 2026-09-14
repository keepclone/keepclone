package com.keepclone.backend.attachment

import com.keepclone.backend.account.StorageFigures
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository
import java.util.UUID

/** Where one address of an account stands, read without any of its bytes. */
enum class BlobState {
    /** The account holds the bytes. */
    STORED,

    /** A device deleted the blob, and a marker holds its address. */
    DELETED,
}

/** What an insert found at the address it wrote to. */
enum class BlobInsert {
    /** This call stored the bytes. */
    INSERTED,

    /** The account already held them, and the row was left as it was. */
    ALREADY_STORED,

    /** A marker holds the address, and nothing was stored. */
    DELETED,
}

/** What a download finds at an address. */
sealed interface FoundBlob {

    /** The bytes, exactly as they were stored. */
    class Stored(val bytes: ByteArray) : FoundBlob

    /** The marker a delete left in their place. */
    data object Deleted : FoundBlob
}

/**
 * The `attachment_blobs` table: an account's encrypted attachments, each
 * addressed by the hash of its own ciphertext, and the markers deleted ones
 * leave behind.
 *
 * Plain SQL rather than JPA, for the reasons `sync/` uses it: an insert whose
 * answer is whether it inserted, and an upsert that blanks a row in place.
 * None of it is ever navigated as an object graph, and a `@Lob` mapped
 * through JPA would stream badly for a table with no mutable identity.
 *
 * Every method takes `accountId` and filters by it. A blob is unreachable from
 * another account's token even when that account names its hash exactly, which
 * is the isolation the composite key makes structural rather than remembered.
 */
@Repository
class BlobsRepository(private val jdbc: JdbcClient) {

    /**
     * Stores [bytes] under [ciphertextHash], unless the address is taken.
     *
     * `do nothing` on a conflict, so a replay never rewrites the row it
     * finds, and a marker is never turned back into bytes. What the conflict
     * was is read in a second statement rather than in the insert: under
     * read committed that statement sees the row a concurrent writer has
     * just committed, where the insert's own snapshot would not.
     *
     * The primary key is what serialises this against a delete of the same
     * address. Whichever of the two inserts second waits for the first to
     * commit and then conflicts, so a delete that has answered always wins.
     */
    fun insert(
        accountId: UUID,
        ciphertextHash: String,
        bytes: ByteArray,
    ): BlobInsert {
        val inserted = jdbc.sql(
            """
            insert into attachment_blobs
                (account_id, ciphertext_hash, bytes, size_bytes)
            values (:accountId, :ciphertextHash, :bytes, :sizeBytes)
            on conflict (account_id, ciphertext_hash) do nothing
            returning true
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("ciphertextHash", ciphertextHash)
            .param("bytes", bytes)
            .param("sizeBytes", bytes.size)
            .query(Boolean::class.java)
            .optional()
            .isPresent
        if (inserted) return BlobInsert.INSERTED
        return when (checkNotNull(stateOf(accountId, ciphertextHash))) {
            BlobState.STORED -> BlobInsert.ALREADY_STORED
            BlobState.DELETED -> BlobInsert.DELETED
        }
    }

    /**
     * Where [ciphertextHash] stands, or null when this account never stored
     * anything there.
     *
     * **This statement must never name `bytes`.** It is what an upload asks
     * before it decides whether it needs room, and a replay of a 10 MiB blob
     * would otherwise be read back in full to answer a yes or no.
     */
    fun stateOf(accountId: UUID, ciphertextHash: String): BlobState? = jdbc.sql(
        """
        select deleted from attachment_blobs
        where account_id = :accountId and ciphertext_hash = :ciphertextHash
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("ciphertextHash", ciphertextHash)
        .query(Boolean::class.java)
        .optional()
        .map { deleted -> if (deleted) BlobState.DELETED else BlobState.STORED }
        .orElse(null)

    /**
     * A blob's bytes or the marker left in their place, in one lookup; null
     * when this account never stored anything at the address.
     */
    fun find(accountId: UUID, ciphertextHash: String): FoundBlob? = jdbc.sql(
        """
        select deleted, bytes from attachment_blobs
        where account_id = :accountId and ciphertext_hash = :ciphertextHash
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("ciphertextHash", ciphertextHash)
        .query { rs, _ ->
            if (rs.getBoolean("deleted")) {
                FoundBlob.Deleted
            } else {
                FoundBlob.Stored(rs.getBytes("bytes"))
            }
        }
        .optional()
        .orElse(null)

    /**
     * Leaves a marker at [ciphertextHash]: the bytes go, the address stays
     * refused.
     *
     * One statement for every case, which is what makes a delete answer the
     * same whatever it finds. A stored blob is blanked in place, an address
     * never stored gets a marker too -- an upload still on its way there
     * must be refused as well -- and a marker is left untouched, so a repeat
     * writes nothing.
     */
    fun markDeleted(accountId: UUID, ciphertextHash: String) {
        jdbc.sql(
            """
            insert into attachment_blobs
                (account_id, ciphertext_hash, bytes, size_bytes, deleted)
            values (:accountId, :ciphertextHash, null, 0, true)
            on conflict (account_id, ciphertext_hash)
                do update set deleted = true, bytes = null, size_bytes = 0
                where not attachment_blobs.deleted
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("ciphertextHash", ciphertextHash)
            .update()
    }

    /**
     * How many blobs this account holds, and what they come to.
     *
     * **This statement must never name `bytes`**: it walks every blob the
     * account has, and selecting the column would drag an account's entire
     * attachment storage through JVM heap to answer a question about sizes.
     * `size_bytes` is stored for exactly this.
     *
     * **Over live rows only.** A marker is a fact about an address rather
     * than a blob, the way a tombstone on sync's side is a fact about a
     * record rather than a version of it, so it adds to neither number. Its
     * `size_bytes` is 0 all the same, so the sum would not move if it were
     * counted; the count would.
     *
     * `sum` over no rows is null, so an account holding no attachments
     * would otherwise answer with an absent figure rather than a zero one.
     */
    fun storageFigures(accountId: UUID): StorageFigures = jdbc.sql(
        """
        select count(*) as count, coalesce(sum(size_bytes), 0) as bytes
        from attachment_blobs
        where account_id = :accountId and not deleted
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .query { rs, _ ->
            StorageFigures(
                count = rs.getLong("count"),
                bytes = rs.getLong("bytes"),
            )
        }
        .single()
}
