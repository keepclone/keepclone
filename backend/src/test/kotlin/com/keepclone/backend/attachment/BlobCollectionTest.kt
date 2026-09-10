package com.keepclone.backend.attachment

import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.test.context.TestConfiguration
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Bean
import org.springframework.context.annotation.Import
import org.springframework.context.annotation.Primary
import org.springframework.http.HttpStatus
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.test.web.servlet.MockMvc
import org.springframework.test.web.servlet.MvcResult
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.security.MessageDigest
import java.time.Duration
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The two rails the server holds, and the one interleaving that would let a
 * live blob be deleted.
 *
 * Collection has four rails and the first two run on the device
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md`). What is here is
 * rail 3 -- the account has not moved since the proposal was computed -- and
 * rail 4, the grace window that covers a sibling which has uploaded a blob
 * and not yet pushed the note referencing it.
 *
 * A blob is aged by rewriting `created_at` rather than by waiting out the
 * configured window, so both sides of that window are reachable in a test
 * that takes no time at all.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class, BlobCollectionTest.SeamedBlobs::class)
class BlobCollectionTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val blobs: InterleavingBlobs,
    private val jdbc: JdbcClient,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var deviceA: String
    private lateinit var deviceB: String

    @BeforeEach
    fun setUp() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        deviceA = api.enrol(apiKey, "device-a")
        deviceB = api.enrol(apiKey, "device-b")
    }

    @Test
    fun `a proposal collects the blobs it names once they are past the window`() {
        val hash = uploadAged("an orphaned attachment")

        val answer = collect(deviceA, hash)

        assertThat(collectedIn(answer)).containsExactly(hash)
        assertThat(keptIn(answer)).isEmpty()
        assertThat(api.downloadBlob(deviceA, hash).response.status)
            .isEqualTo(HttpStatus.NOT_FOUND.value())
    }

    @Test
    fun `a blob younger than the window survives and is named as kept`() {
        val bytes = ciphertext("uploaded a moment ago")
        val hash = sha256(bytes)
        api.uploadBlob(deviceA, hash, bytes)

        val answer = collect(deviceA, hash)

        assertThat(collectedIn(answer)).isEmpty()
        assertThat(keptIn(answer)).containsExactly(hash to "too_young")
        assertThat(api.downloadBlob(deviceA, hash).response.status)
            .isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `re-uploading bytes the account already holds makes the blob young again`() {
        val bytes = ciphertext("an image attached to a second note")
        val hash = uploadAged(bytes)

        // The dedup hit. It stores nothing, and refreshing the timestamp is
        // the whole of what it does -- without which attaching an image the
        // account already has would leave it collectable while the note
        // referencing it was still in the outbox.
        api.uploadBlob(deviceB, hash, bytes)
        val answer = collect(deviceA, hash)

        assertThat(collectedIn(answer)).isEmpty()
        assertThat(keptIn(answer)).containsExactly(hash to "too_young")
    }

    @Test
    fun `a proposal computed before another device wrote is refused whole`() {
        val first = uploadAged("one orphan")
        val second = uploadAged("another orphan")
        val stale = observedSeq(deviceA)
        push(deviceB)

        val refused = api.collectBlobs(deviceA, stale, listOf(first, second))

        assertThat(refused.response.status).isEqualTo(HttpStatus.CONFLICT.value())
        assertThat(api.readJson(refused)["error"].asString())
            .isEqualTo("account_seq_moved")
        // Whole, not partly: the note that device wrote may reference either
        // of these, and this proposal never saw it.
        assertThat(storedHashes(deviceA)).containsExactlyInAnyOrder(first, second)
    }

    @Test
    fun `the same proposal lands once it names the position the account is at`() {
        val hash = uploadAged("an orphan behind a sibling's write")
        push(deviceB)

        val answer = collect(deviceA, hash)

        assertThat(collectedIn(answer)).containsExactly(hash)
    }

    @Test
    fun `a push cannot commit while a proposal holds the account`() {
        val hash = uploadAged("an orphan a sibling is racing")
        val pushed = pushDuringNextCollect(deviceB)

        api.collectBlobs(deviceA, observedSeq(deviceA), listOf(hash))

        // The assertion the lock exists for. Rail 3 reads `accounts.last_seq`
        // and holds the row, so a sequence cannot be allocated between the
        // answer and the delete acting on it. Without the lock the read is
        // still truthful and the push lands in that gap, which closes the
        // race *nearly* -- a different claim from the one on file.
        assertThat(pushed.committedDuringCollect).isFalse()
        assertThat(pushed.seq).isGreaterThan(0)
    }

    @Test
    fun `a hash the account no longer holds is neither collected nor kept`() {
        val gone = sha256(ciphertext("never stored here"))

        val answer = collect(deviceA, gone)

        // There is nothing to say about it: the caller wanted it gone and it
        // is. Saying so would make a device treat a settled hash as work.
        assertThat(collectedIn(answer)).isEmpty()
        assertThat(keptIn(answer)).isEmpty()
    }

    @Test
    fun `a proposal cannot collect another account's blob`() {
        val hash = uploadAged("an attachment belonging to someone else")
        val stranger = api.enrolNewAccount("device-x")

        val answer = collect(stranger, hash)

        assertThat(collectedIn(answer)).isEmpty()
        assertThat(storedHashes(deviceA)).containsExactly(hash)
    }

    /**
     * Stores a blob and backdates it clear of the grace window.
     *
     * Rewriting `created_at` rather than waiting: the window is an hour by
     * configuration, and what the test needs is a blob on the far side of it.
     */
    private fun uploadAged(marker: String): String = uploadAged(ciphertext(marker))

    private fun uploadAged(bytes: ByteArray): String {
        val hash = sha256(bytes)
        api.uploadBlob(deviceA, hash, bytes)
        jdbc.sql(
            """
            update attachment_blobs
            set created_at = now() - make_interval(secs => :secs)
            where ciphertext_hash = :hash
            """.trimIndent(),
        )
            .param("secs", Duration.ofDays(1).toSeconds())
            .param("hash", hash)
            .update()
        return hash
    }

    /**
     * Arranges for a push to be attempted in the middle of the next
     * collection, after rail 3 has answered and before anything is deleted.
     *
     * The push runs on a thread of its own because the collection's
     * transaction is bound to the calling thread, and it is *awaited with a
     * timeout* rather than joined: under the lock it cannot finish until the
     * collection commits, so joining here would wait for a transaction that
     * is waiting for this.
     */
    private fun pushDuringNextCollect(token: String): InterleavedPush {
        val push = InterleavedPush()
        blobs.onceBeforeDelete {
            val thread = Thread {
                push.run { api.readJson(api.push(token, pushBody())) }
            }
            thread.start()
            push.awaitWhileCollecting()
            racingPush.set(thread)
        }
        return push
    }

    private val racingPush = AtomicReference<Thread?>(null)

    /** A push scheduled into a collection, and whether it got in. */
    private inner class InterleavedPush {

        private val committed = CountDownLatch(1)
        private val ack = AtomicReference<Result<JsonNode>>()
        var committedDuringCollect: Boolean = false
            private set

        fun run(call: () -> JsonNode) {
            ack.set(runCatching(call))
            committed.countDown()
        }

        fun awaitWhileCollecting() {
            committedDuringCollect = committed.await(1, TimeUnit.SECONDS)
        }

        val seq: Long
            get() {
                racingPush.get()?.join()
                return checkNotNull(ack.get()) { "the collection never ran the push" }
                    .getOrThrow()["first_seq"]
                    .asLong()
            }
    }

    /** Proposes [hashes] against the position [token] has just pulled to. */
    private fun collect(token: String, vararg hashes: String): JsonNode =
        api.readJson(api.collectBlobs(token, observedSeq(token), hashes.toList()))

    private fun push(token: String) {
        api.push(token, pushBody())
    }

    private fun pushBody() = """
        {
          "snapshots": [
            {"client_change_id": "${UUID.randomUUID()}",
             "record_id": "${UUID.randomUUID()}", "content_json": "{}"}
          ]
        }
    """.trimIndent()

    /** The account position a device has pulled up to, as it would read it. */
    private fun observedSeq(token: String): Long =
        api.readJson(api.pull(token))["next_cursor"]["value"].asString().toLong()

    private fun storedHashes(token: String): List<String> =
        hashesIn(api.listBlobs(token))

    private fun ciphertext(marker: String) = marker.toByteArray()

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString(separator = "") { "%02x".format(it) }

    // `values()` rather than iterating the node: Jackson 3 gives JsonNode its
    // own `map`, which shadows the one on Iterable and returns a single value.
    private fun hashesIn(result: MvcResult): List<String> =
        api.readJson(result)["blobs"].values()
            .map { it["ciphertext_hash"].asString() }

    private fun collectedIn(answer: JsonNode): List<String> =
        answer["collected"].values().map { it.asString() }

    private fun keptIn(answer: JsonNode): List<Pair<String, String>> =
        answer["kept"].values().map {
            it["ciphertext_hash"].asString() to it["reason"].asString()
        }

    @TestConfiguration(proxyBeanMethods = false)
    class SeamedBlobs {

        /**
         * Takes precedence over the scanned repository, so a collection runs
         * through the seam without the production code knowing one exists.
         */
        @Bean
        @Primary
        fun interleavingBlobs(jdbc: JdbcClient) = InterleavingBlobs(jdbc)
    }

    /**
     * A repository that lets a test attempt a push mid-collection.
     *
     * The action runs immediately before the delete, which is after rail 3
     * has read the account and taken its lock -- exactly the gap an unlocked
     * read would leave open.
     */
    class InterleavingBlobs(jdbc: JdbcClient) : BlobsRepository(jdbc) {

        private val pending = AtomicReference<(() -> Unit)?>(null)

        /** Runs [action] once, just before the next delete. */
        fun onceBeforeDelete(action: () -> Unit) = pending.set(action)

        override fun deleteOlderThan(
            accountId: UUID,
            ciphertextHashes: Collection<String>,
            graceSeconds: Long,
        ): List<String> {
            pending.getAndSet(null)?.invoke()
            return super.deleteOlderThan(accountId, ciphertextHashes, graceSeconds)
        }
    }
}
