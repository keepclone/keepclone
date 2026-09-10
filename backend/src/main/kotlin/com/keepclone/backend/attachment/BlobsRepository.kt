package com.keepclone.backend.attachment

import com.keepclone.backend.account.StorageFigures
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository
import java.util.UUID

/** One blob's address and its size, without any of its bytes. */
data class StoredBlob(val ciphertextHash: String, val sizeBytes: Int)

/**
 * The `attachment_blobs` table: an account's encrypted attachments, each
 * addressed by the hash of its own ciphertext.
 *
 * Plain SQL rather than JPA, for the reasons `sync/` uses it: an upsert whose
 * answer is whether it inserted, a keyset page, and a delete whose safety rail
 * is a predicate in the statement. None of it is ever navigated as an object
 * graph, and a `@Lob` mapped through JPA would stream badly for a table with
 * no mutable identity.
 *
 * Every method takes `accountId` and filters by it. A blob is unreachable from
 * another account's token even when that account names its hash exactly, which
 * is the isolation the composite key makes structural rather than remembered.
 */
@Repository
class BlobsRepository(private val jdbc: JdbcClient) {

    /**
     * Stores [bytes] under [ciphertextHash], or makes an already-stored blob
     * young again.
     *
     * Returns true when this call is what put the row there, which is what
     * separates a 201 from a 200.
     *
     * `do update` rather than `do nothing`, and the update is the timestamp:
     * a re-upload of bytes the account already holds is exactly the case the
     * grace-window rail exists for -- a device attaching an image the account
     * already has, about to push the note that references it -- and leaving
     * `created_at` at the first upload's value would leave that blob
     * collectable the moment the second device touched it.
     *
     * `xmax = 0` is Postgres' own answer to "was this row inserted rather than
     * updated": a freshly inserted tuple has no deleting transaction stamped
     * on it, and an updated one carries the transaction that superseded its
     * predecessor.
     */
    fun upsert(
        accountId: UUID,
        ciphertextHash: String,
        bytes: ByteArray,
    ): Boolean = jdbc.sql(
        """
        insert into attachment_blobs
            (account_id, ciphertext_hash, bytes, size_bytes)
        values (:accountId, :ciphertextHash, :bytes, :sizeBytes)
        on conflict (account_id, ciphertext_hash)
            do update set created_at = now()
        returning (xmax = 0) as inserted
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("ciphertextHash", ciphertextHash)
        .param("bytes", bytes)
        .param("sizeBytes", bytes.size)
        .query(Boolean::class.java)
        .single()

    /** A blob's bytes, or null when this account holds no such address. */
    fun findBytes(accountId: UUID, ciphertextHash: String): ByteArray? = jdbc.sql(
        """
        select bytes from attachment_blobs
        where account_id = :accountId and ciphertext_hash = :ciphertextHash
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("ciphertextHash", ciphertextHash)
        .query(ByteArray::class.java)
        .optional()
        .orElse(null)

    /**
     * A page of the account's stored set, in hash order, resumed strictly
     * after [afterCiphertextHash].
     *
     * **This statement must never name `bytes`.** It is what a collecting
     * device subtracts its reference set from, so it walks every blob the
     * account has; selecting the column would drag an account's entire
     * attachment storage through JVM heap to answer a question about sizes.
     * `size_bytes` is stored for exactly this reason.
     *
     * Keyset rather than offset, on the primary key, so a caller that pages
     * while blobs are being uploaded or collected still sees each address at
     * most once.
     */
    fun page(
        accountId: UUID,
        afterCiphertextHash: String?,
        limit: Int,
    ): List<StoredBlob> {
        val resume =
            if (afterCiphertextHash == null) "" else "and ciphertext_hash > :after "
        val spec = jdbc.sql(
            """
            select ciphertext_hash, size_bytes from attachment_blobs
            where account_id = :accountId $resume
            order by ciphertext_hash
            limit :limit
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("limit", limit)
        afterCiphertextHash?.let { spec.param("after", it) }
        return spec.query { rs, _ ->
            StoredBlob(
                ciphertextHash = rs.getString("ciphertext_hash"),
                sizeBytes = rs.getInt("size_bytes"),
            )
        }.list()
    }

    /**
     * How many blobs this account holds, and what they come to.
     *
     * **This statement must never name `bytes`**, for the reason [page]
     * does not: it walks every blob the account has, and selecting the
     * column would drag an account's entire attachment storage through JVM
     * heap to answer a question about sizes. `size_bytes` is stored for
     * exactly this.
     *
     * `count(*)` rather than a count over `size_bytes`, unlike sync's side
     * of the same question: every blob row has bytes, so there is no row
     * here that is a fact about a blob rather than a blob.
     *
     * `sum` over no rows is null, so an account holding no attachments
     * would otherwise answer with an absent figure rather than a zero one.
     */
    fun storageFigures(accountId: UUID): StorageFigures = jdbc.sql(
        """
        select count(*) as count, coalesce(sum(size_bytes), 0) as bytes
        from attachment_blobs
        where account_id = :accountId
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

    /**
     * Deletes the named blobs that are older than [graceSeconds], answering
     * with the addresses it actually removed.
     *
     * The window is a predicate in the statement rather than a branch in
     * Kotlin, which buys two things: no blob's timestamp is ever read out, and
     * the age test is evaluated in the same statement as the delete, so
     * nothing can age past the window between the two. `now()` is the
     * transaction's own start time and the same clock `created_at` defaults
     * to, so the comparison never crosses a machine boundary.
     */
    fun deleteOlderThan(
        accountId: UUID,
        ciphertextHashes: Collection<String>,
        graceSeconds: Long,
    ): List<String> {
        if (ciphertextHashes.isEmpty()) return emptyList()
        return jdbc.sql(
            """
            delete from attachment_blobs
            where account_id = :accountId
              and ciphertext_hash in (:ciphertextHashes)
              and created_at < now() - make_interval(secs => :graceSeconds)
            returning ciphertext_hash
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("ciphertextHashes", ciphertextHashes)
            .param("graceSeconds", graceSeconds)
            .query { rs, _ -> rs.getString("ciphertext_hash") }
            .list()
    }

    /**
     * Which of [ciphertextHashes] this account still holds.
     *
     * Read after the delete above, so what comes back is what the delete
     * declined to remove. A named hash in neither answer is one the account
     * does not have at all, which needs no entry in either.
     */
    fun existing(
        accountId: UUID,
        ciphertextHashes: Collection<String>,
    ): List<String> {
        if (ciphertextHashes.isEmpty()) return emptyList()
        return jdbc.sql(
            """
            select ciphertext_hash from attachment_blobs
            where account_id = :accountId
              and ciphertext_hash in (:ciphertextHashes)
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("ciphertextHashes", ciphertextHashes)
            .query { rs, _ -> rs.getString("ciphertext_hash") }
            .list()
    }
}
