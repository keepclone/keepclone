package com.keepclone.backend.sync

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
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.util.UUID
import java.util.concurrent.atomic.AtomicReference

/**
 * Pins the cursor against the interleaving that could lose a record for good.
 *
 * `pull` reads twice: the account's high-water mark, and a page of rows. A
 * push that commits between those two reads is the case that matters -- read
 * the mark last and it already counts that push while the page does not
 * contain it, so the cursor moves past a row the caller never received and no
 * later pull can reach it.
 *
 * The interleaving is produced deliberately rather than raced for: an
 * [InterleavingChangeLogStore] commits a real push at exactly that point, so
 * the test either passes or fails and never flakes.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class, PullCursorRaceTest.SeamedChangeLog::class)
class PullCursorRaceTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val changeLog: InterleavingChangeLogStore,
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
    fun `a push committing during a pull is not skipped by the cursor`() {
        api.push(deviceA, pushBody(UUID.randomUUID().toString()))
        val racedRecord = UUID.randomUUID().toString()
        val raced = pushDuringNextPull(deviceA, racedRecord)

        val pulled = api.readJson(api.pull(deviceB))

        val cursor = cursorIn(pulled)
        assertThat(seqsIn(pulled)).doesNotContain(raced.seq)
        assertThat(cursor).isLessThan(raced.seq)
        // The record the race hid is still reachable, which is the whole of
        // what a cursor promises.
        assertThat(recordIdsPulledFrom(cursor)).contains(racedRecord)
    }

    @Test
    fun `a push committing during an empty pull is not skipped either`() {
        // An empty page takes the other branch -- it skips to the high-water
        // mark rather than stopping at the last row read -- so it needs
        // pinning separately, and it is the branch a caught-up device takes
        // every five seconds.
        api.push(deviceA, pushBody(UUID.randomUUID().toString()))
        val caughtUp = cursorIn(api.readJson(api.pull(deviceB)))
        val racedRecord = UUID.randomUUID().toString()
        val raced = pushDuringNextPull(deviceA, racedRecord)

        val pulled = api.readJson(api.pull(deviceB, caughtUp.toString()))

        val cursor = cursorIn(pulled)
        assertThat(pulled["snapshots"]).isEmpty()
        assertThat(cursor).isLessThan(raced.seq)
        assertThat(recordIdsPulledFrom(cursor)).contains(racedRecord)
    }

    /**
     * Arranges for a push to commit in the middle of the next pull.
     *
     * The push runs on a thread of its own because the pull's transaction is
     * bound to the calling thread: pushing on that thread would join that
     * transaction rather than commit beside it, which is not the situation
     * being tested.
     */
    private fun pushDuringNextPull(
        token: String,
        recordId: String,
    ): InterleavedPush {
        val push = InterleavedPush()
        changeLog.onceAfterRowQuery {
            val thread = Thread {
                push.completeWith(
                    runCatching {
                        api.readJson(api.push(token, pushBody(recordId)))
                    },
                )
            }
            thread.start()
            thread.join()
        }
        return push
    }

    /** The push scheduled into a pull; its sequence is known once it ran. */
    private class InterleavedPush {

        private val ack = AtomicReference<Result<JsonNode>>()

        fun completeWith(result: Result<JsonNode>) = ack.set(result)

        val seq: Long
            get() = checkNotNull(ack.get()) { "the pull never ran the push" }
                .getOrThrow()["first_seq"]
                .asLong()
    }

    private fun cursorIn(pulled: JsonNode): Long =
        pulled["next_cursor"]["value"].asString().toLong()

    // `values()` rather than iterating the node: Jackson 3 gives JsonNode its
    // own `map`, which shadows the one on Iterable and returns a single value.
    private fun seqsIn(pulled: JsonNode): List<Long> =
        pulled["snapshots"].values().map { it["seq"].asLong() }

    private fun recordIdsPulledFrom(cursor: Long): List<String> =
        api.readJson(api.pull(deviceB, cursor.toString()))["snapshots"]
            .values()
            .map { it["record_id"].asString() }

    private fun pushBody(recordId: String) = """
        {
          "snapshots": [
            {"client_change_id": "${UUID.randomUUID()}",
             "record_id": "$recordId", "content_json": "{}"}
          ]
        }
    """.trimIndent()

    @TestConfiguration(proxyBeanMethods = false)
    class SeamedChangeLog {

        /**
         * Takes precedence over the scanned store, so `pull` runs through the
         * seam without the production code knowing a seam exists.
         */
        @Bean
        @Primary
        fun interleavingChangeLogStore(jdbc: JdbcClient) =
            InterleavingChangeLogStore(jdbc)
    }

    /**
     * A store that lets a test commit a push in the middle of a pull.
     *
     * The action runs immediately after the page of rows is read, which lies
     * between `pull`'s two reads whichever order they are issued in -- so one
     * test describes both the bug and the fix.
     */
    class InterleavingChangeLogStore(jdbc: JdbcClient) : ChangeLogStore(jdbc) {

        private val pending = AtomicReference<(() -> Unit)?>(null)

        /** Runs [action] once, right after the next page of rows is read. */
        fun onceAfterRowQuery(action: () -> Unit) = pending.set(action)

        override fun snapshotsAfter(
            accountId: UUID,
            afterSeq: Long,
            limit: Int,
        ): List<SnapshotRow> {
            val rows = super.snapshotsAfter(accountId, afterSeq, limit)
            pending.getAndSet(null)?.invoke()
            return rows
        }
    }
}
