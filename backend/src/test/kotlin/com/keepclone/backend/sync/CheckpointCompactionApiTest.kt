package com.keepclone.backend.sync

import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.util.UUID

/**
 * What a checkpoint push deletes, what it must leave, and what a device
 * reads afterwards.
 *
 * A push that stores a checkpoint deletes its record's deltas at or below
 * the checkpoint's `pulled_through_seq` and all but the newest three
 * checkpoints -- or all but that one, when it says `cuts_history`; pull and
 * `records:fetch` answer a record with its newest
 * checkpoint and the deltas still stored. Every test reads the log back the
 * way a device does -- a pull drained page by page from a cursor -- and the
 * page size is one, so every omission is exercised across a page boundary.
 * What the table still holds is read straight from it, because the older
 * checkpoints kept for history are exactly the rows no read returns.
 */
@SpringBootTest(properties = ["keepclone.sync.pull-page-size=1"])
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class CheckpointCompactionApiTest @Autowired constructor(
    mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
    private val jdbc: JdbcClient,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var writerA: String
    private lateinit var writerB: String
    private lateinit var freshDevice: String
    private lateinit var recordId: String

    @BeforeEach
    fun setUp() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        writerA = api.enrol(apiKey, "writer-a")
        writerB = api.enrol(apiKey, "writer-b")
        freshDevice = api.enrol(apiKey, "fresh-device")
        recordId = UUID.randomUUID().toString()
    }

    @Test
    fun `a delta pushed between a writer's pull and checkpoint is kept`() {
        delta(writerA, "a1")
        val pulledByA = drainedCursor(writerA)
        delta(writerB, "b1")

        checkpoint(writerA, "A through a1", pulledThroughSeq = pulledByA)

        // b1 is behind the checkpoint in the log without being in it, so
        // it is the one delta that must survive and reach a fresh device;
        // a1 is inside the checkpoint and is deleted.
        assertThat(storedContents()).containsExactly("b1", "A through a1")
        assertThat(pulledContents(freshDevice))
            .containsExactly("b1", "A through a1")
    }

    @Test
    fun `a checkpoint whose writer missed the newest one is refused`() {
        delta(writerA, "d1")
        val throughD1 = drainedCursor(writerB)
        delta(writerA, "d2")
        checkpoint(writerA, "A through d2", drainedCursor(writerA))

        val ack = api.readJson(
            api.push(
                writerB,
                rowBody(content = "B", pulledThroughSeq = throughD1),
            ),
        )

        // Stored as the newest, it would be all a fresh device reads, and
        // d2 is deleted already.
        assertThat(ack["rejected"][0]["reason"].asString())
            .isEqualTo("pulled_through_seq_behind_checkpoint")
        assertThat(ack["rejected"][0]["field"].asString())
            .isEqualTo("pulledThroughSeq")
        assertThat(pulledContents(freshDevice)).containsExactly("A through d2")
    }

    @Test
    fun `a checkpoint whose writer pulled the newest one is stored`() {
        delta(writerA, "d1")
        checkpoint(writerA, "A", drainedCursor(writerA))

        checkpoint(writerB, "B", drainedCursor(writerB))

        assertThat(pulledContents(freshDevice)).containsExactly("B")
    }

    @Test
    fun `a fresh device pulls the newest checkpoint and later deltas`() {
        linearHistory(checkpoints = 5)
        delta(writerA, "tail 1")
        delta(writerA, "tail 2")

        assertThat(pulledContents(freshDevice))
            .containsExactly("checkpoint 4", "tail 1", "tail 2")
        assertThat(fetchedContents())
            .containsExactly("checkpoint 4", "tail 1", "tail 2")
    }

    @Test
    fun `compaction keeps three checkpoints and deletes held deltas`() {
        linearHistory(checkpoints = 5)
        delta(writerA, "tail")

        assertThat(storedContents()).containsExactly(
            "checkpoint 2", "checkpoint 3", "checkpoint 4", "tail",
        )
        val figures = api.readJson(api.fetchRecords(writerB, listOf(recordId)))
        assertThat(figures["storage_by_record_id"][recordId]["snapshot_count"]
            .asLong()).isEqualTo(4)
    }

    @Test
    fun `an older checkpoint kept for history is never pulled`() {
        linearHistory(checkpoints = 3)

        assertThat(storedContents()).contains("checkpoint 0", "checkpoint 1")
        assertThat(pulledContents(freshDevice)).containsExactly("checkpoint 2")
    }

    @Test
    fun `a replayed checkpoint stores and deletes nothing more`() {
        linearHistory(checkpoints = 4)
        val body = rowBody(
            content = "checkpoint again",
            pulledThroughSeq = drainedCursor(writerA),
        )
        api.push(writerA, body)
        delta(writerB, "after the checkpoint")
        val stored = storedContents()

        val replay = api.readJson(api.push(writerA, body))

        assertThat(replay.has("first_seq")).isFalse()
        assertThat(replay["rejected"]).isEmpty()
        assertThat(storedContents()).isEqualTo(stored)
    }

    @Test
    fun `a replayed checkpoint is acknowledged after a newer one landed`() {
        delta(writerA, "d1")
        val body = rowBody(
            content = "A",
            pulledThroughSeq = drainedCursor(writerA),
        )
        val first = api.readJson(api.push(writerA, body))
        checkpoint(writerB, "B", drainedCursor(writerB))

        val replay = api.readJson(api.push(writerA, body))

        assertThat(replay["rejected"]).isEmpty()
        assertThat(replay["seq_by_client_change_id"])
            .isEqualTo(first["seq_by_client_change_id"])
    }

    @Test
    fun `a cursor among deleted deltas still reaches the checkpoint`() {
        delta(writerA, "d1")
        delta(writerA, "d2")
        val cursorOfB = drainedCursor(writerB)
        delta(writerA, "d3")
        checkpoint(writerA, "through d3", drainedCursor(writerA))

        assertThat(storedContents()).containsExactly("through d3")
        assertThat(pulledContents(writerB, from = cursorOfB))
            .containsExactly("through d3")
    }

    @Test
    fun `a checkpoint superseded between pages gives way to the newer one`() {
        val other = UUID.randomUUID().toString()
        pushRow(writerA, rowBody(recordId = other, content = "other"))
        delta(writerA, "d1")
        checkpoint(writerA, "first", drainedCursor(writerA))
        val firstPage = api.readJson(api.pull(freshDevice))
        linearHistory(checkpoints = 3)

        val rest = pulledContents(
            freshDevice,
            from = firstPage["next_cursor"]["value"].asString().toLong(),
        )

        assertThat(contentsOf(firstPage)).containsExactly("other")
        assertThat(rest).containsExactly("checkpoint 2")
    }

    @Test
    fun `a checkpoint that cuts leaves its record that one checkpoint`() {
        linearHistory(checkpoints = 3)
        delta(writerB, "a delta of its own")

        cuttingCheckpoint(writerA, "the cut", drainedCursor(writerA))

        // The three checkpoints kept as history each hold the name the cut
        // exists to drop, so keeping any of them would keep it.
        assertThat(storedContents()).containsExactly("the cut")
        assertThat(pulledContents(freshDevice)).containsExactly("the cut")
    }

    @Test
    fun `a checkpoint that cuts leaves another record's history alone`() {
        val other = UUID.randomUUID().toString()
        linearHistory(checkpoints = 3, recordId = other)
        linearHistory(checkpoints = 3)

        cuttingCheckpoint(writerA, "the cut", drainedCursor(writerA))

        assertThat(storedContents(other)).containsExactly(
            "checkpoint 0", "checkpoint 1", "checkpoint 2",
        )
    }

    @Test
    fun `a checkpoint that cuts keeps a delta pushed above its position`() {
        delta(writerA, "a1")
        val pulledByA = drainedCursor(writerA)
        delta(writerB, "b1")

        cuttingCheckpoint(writerA, "cut through a1", pulledByA)

        // The cut drops history, never a change it does not hold: b1 was
        // pushed after its writer pulled, so the cut is not behind it.
        assertThat(storedContents()).containsExactly("b1", "cut through a1")
        assertThat(pulledContents(freshDevice))
            .containsExactly("b1", "cut through a1")
    }

    @Test
    fun `a replayed cut deletes nothing the log gained since`() {
        delta(writerA, "d1")
        val body = rowBody(
            content = "the cut",
            pulledThroughSeq = drainedCursor(writerA),
            cutsHistory = true,
        )
        api.push(writerA, body)
        checkpoint(writerB, "after the cut", drainedCursor(writerB))

        val replay = api.readJson(api.push(writerA, body))

        // Compaction follows a checkpoint this push stored, and a replay
        // stores none -- so the newer checkpoint is not compacted away by a
        // retry whose depth of one would now name it.
        assertThat(replay["rejected"]).isEmpty()
        assertThat(storedContents())
            .containsExactly("the cut", "after the cut")
    }

    @Test
    fun `a delta claiming to cut history is refused for its record only`() {
        assertRefusedAlone(
            rowJson(kind = "delta", cutsHistory = true),
            reason = "cuts_history_unexpected",
            field = "cutsHistory",
        )
    }

    @Test
    fun `a delta saying it cuts nothing is stored`() {
        val ack = pushRow(writerA, rowBody(content = "d1", cutsHistory = false))

        assertThat(ack["rejected"]).isEmpty()
        assertThat(pulledContents(freshDevice)).containsExactly("d1")
    }

    @Test
    fun `a dump of sync_snapshots holds no cuts_history`() {
        delta(writerA, "d1")
        cuttingCheckpoint(writerA, "the cut", drainedCursor(writerA))

        val dump = dumpedRows()
        val columns = snapshotColumns()

        // The flag is used by the push that carries it and written down
        // nowhere: a stored one would tell a dump which records had dropped
        // a history (ADR-0012).
        assertThat(dump).isNotEmpty()
        assertThat(dump).noneMatch { it!!.contains("cuts_history") }
        assertThat(columns).noneMatch { it!!.contains("cuts_history") }
        assertThat(pulledRows(freshDevice)).noneMatch { it.has("cuts_history") }
    }

    @Test
    fun `a dump of sync_snapshots holds no pulled_through_seq`() {
        delta(writerA, "d1")
        delta(writerB, "d2")
        checkpoint(writerA, "c1", drainedCursor(writerA))

        val dump = dumpedRows()
        val columns = snapshotColumns()

        assertThat(dump).isNotEmpty()
        assertThat(dump).noneMatch { it!!.contains("pulled_through") }
        assertThat(columns).noneMatch { it!!.contains("pulled_through") }
    }

    @Test
    fun `a pulled row carries its kind and no position`() {
        delta(writerA, "d1")
        checkpoint(writerA, "c1", drainedCursor(writerA))
        delta(writerA, "d2")

        val rows = pulledRows(freshDevice)

        assertThat(rows.map { it["kind"].asString() })
            .containsExactly("checkpoint", "delta")
        assertThat(rows).noneMatch { it.has("pulled_through_seq") }
    }

    @Test
    fun `a row without a kind is refused for its record only`() {
        assertRefusedAlone(
            """{"client_change_id": "${UUID.randomUUID()}",
                "record_id": "$recordId", "content_json": "x"}""",
            reason = "kind_invalid",
            field = "kind",
        )
    }

    @Test
    fun `a row of an unknown kind is refused for its record only`() {
        assertRefusedAlone(
            rowJson(kind = "snapshot"),
            reason = "kind_invalid",
            field = "kind",
        )
    }

    @Test
    fun `a checkpoint without a position is refused for its record only`() {
        assertRefusedAlone(
            rowJson(kind = "checkpoint"),
            reason = "pulled_through_seq_missing",
            field = "pulledThroughSeq",
        )
    }

    @Test
    fun `a delta carrying a position is refused for its record only`() {
        assertRefusedAlone(
            rowJson(kind = "delta", pulledThroughSeq = 0),
            reason = "pulled_through_seq_unexpected",
            field = "pulledThroughSeq",
        )
    }

    @Test
    fun `a checkpoint naming rows the log does not hold refuses the push whole`() {
        // Its own push would allocate the sequence it names, so it would
        // delete a delta stored after the checkpoint was taken. A position
        // the log never reached is one a restore took back, so nothing of
        // the push is stored, the other record's row neither.
        val elsewhere = UUID.randomUUID().toString()
        pushRow(writerA, rowBody(recordId = elsewhere, content = "d1"))
        val otherRecord = UUID.randomUUID().toString()
        val body = """{"snapshots": [
            ${rowJson(kind = "checkpoint", pulledThroughSeq = 2)},
            ${rowBody(recordId = otherRecord, content = "kept").rowOnly()}]}"""

        val result = api.push(writerA, body)

        assertThat(result.response.status).isEqualTo(409)
        assertThat(api.readJson(result)["error"].asString())
            .isEqualTo("log_restarted")
        assertThat(pulledRows(freshDevice).map { it["record_id"].asString() })
            .containsExactly(elsewhere)
    }

    @Test
    fun `a checkpoint naming a negative position is refused`() {
        assertRefusedAlone(
            rowJson(kind = "checkpoint", pulledThroughSeq = -1),
            reason = "pulled_through_seq_out_of_range",
            field = "pulledThroughSeq",
        )
    }

    @Test
    fun `a record's first checkpoint may name the empty log`() {
        val ack = pushRow(
            writerA,
            rowBody(content = "first", pulledThroughSeq = 0),
        )

        assertThat(ack["rejected"]).isEmpty()
        assertThat(pulledContents(freshDevice)).containsExactly("first")
    }

    /**
     * Refuses [invalid] beside a valid row of another record, and checks the
     * refusal names only [invalid] and the other record is stored.
     */
    private fun assertRefusedAlone(
        invalid: String,
        reason: String,
        field: String,
    ) {
        val otherRecord = UUID.randomUUID().toString()
        val body = """{"snapshots": [$invalid,
            ${rowBody(recordId = otherRecord, content = "kept").rowOnly()}]}"""

        val ack = api.readJson(api.push(writerA, body))

        assertThat(ack["rejected"]).hasSize(1)
        assertThat(ack["rejected"][0]["reason"].asString()).isEqualTo(reason)
        assertThat(ack["rejected"][0]["field"].asString()).isEqualTo(field)
        assertThat(pulledRows(freshDevice).map { it["record_id"].asString() })
            .contains(otherRecord)
            .doesNotContain(recordId)
    }

    /**
     * Pushes deltas and checkpoints alternately, each checkpoint taken by a
     * writer that had pulled everything: `delta i`, `checkpoint i`.
     */
    private fun linearHistory(
        checkpoints: Int,
        recordId: String = this.recordId,
    ) {
        repeat(checkpoints) {
            delta(writerA, "delta $it", recordId)
            pushRow(
                writerA,
                rowBody(
                    recordId = recordId,
                    content = "checkpoint $it",
                    pulledThroughSeq = drainedCursor(writerA),
                ),
            )
        }
    }

    private fun delta(
        token: String,
        content: String,
        recordId: String = this.recordId,
    ) = pushRow(token, rowBody(recordId = recordId, content = content))

    private fun checkpoint(
        token: String,
        content: String,
        pulledThroughSeq: Long,
    ) = pushRow(
        token,
        rowBody(content = content, pulledThroughSeq = pulledThroughSeq),
    )

    /** A checkpoint that says its record's history goes with it. */
    private fun cuttingCheckpoint(
        token: String,
        content: String,
        pulledThroughSeq: Long,
    ) = pushRow(
        token,
        rowBody(
            content = content,
            pulledThroughSeq = pulledThroughSeq,
            cutsHistory = true,
        ),
    )

    private fun pushRow(token: String, body: String): JsonNode {
        val ack = api.readJson(api.push(token, body))
        assertThat(ack["rejected"]).isEmpty()
        return ack
    }

    /** A one-row push body; a checkpoint exactly when a position is given. */
    private fun rowBody(
        recordId: String = this.recordId,
        content: String,
        pulledThroughSeq: Long? = null,
        cutsHistory: Boolean? = null,
    ): String {
        val row = mutableMapOf<String, Any>(
            "client_change_id" to UUID.randomUUID().toString(),
            "record_id" to recordId,
            "content_json" to content,
            "kind" to if (pulledThroughSeq == null) "delta" else "checkpoint",
        )
        pulledThroughSeq?.let { row["pulled_through_seq"] = it }
        cutsHistory?.let { row["cuts_history"] = it }
        return objectMapper.writeValueAsString(
            mapOf("snapshots" to listOf(row)),
        )
    }

    /** One row of this test's record as it sits inside a batch. */
    private fun rowJson(
        kind: String,
        pulledThroughSeq: Long? = null,
        cutsHistory: Boolean? = null,
    ): String {
        val position = pulledThroughSeq
            ?.let { """, "pulled_through_seq": $it""" }
            ?: ""
        val cut = cutsHistory?.let { """, "cuts_history": $it""" } ?: ""
        return """{"client_change_id": "${UUID.randomUUID()}",
            "record_id": "$recordId", "content_json": "x",
            "kind": "$kind"$position$cut}"""
    }

    private fun String.rowOnly(): String =
        objectMapper.readTree(this)["snapshots"][0].toString()

    /** Pulls until the log is drained and says where the cursor ended. */
    private fun drainedCursor(token: String): Long {
        var cursor = 0L
        while (true) {
            val page = api.readJson(api.pull(token, cursor.toString()))
            cursor = page["next_cursor"]["value"].asString().toLong()
            if (page["snapshots"].isEmpty) return cursor
        }
    }

    /** Every row a device receives from [from] on, page by page. */
    private fun pulledRows(token: String, from: Long = 0): List<JsonNode> {
        val rows = mutableListOf<JsonNode>()
        var cursor = from
        while (true) {
            val page = api.readJson(api.pull(token, cursor.toString()))
            cursor = page["next_cursor"]["value"].asString().toLong()
            if (page["snapshots"].isEmpty) return rows
            rows += page["snapshots"].values()
        }
    }

    private fun pulledContents(token: String, from: Long = 0): List<String> =
        pulledRows(token, from)
            .filter { it["record_id"].asString() == recordId }
            .map { it["content_json"].asString() }

    private fun fetchedContents(): List<String> =
        contentsOf(api.readJson(api.fetchRecords(writerB, listOf(recordId))))

    private fun contentsOf(answer: JsonNode): List<String> =
        answer["snapshots"].values().map { it["content_json"].asString() }

    /** What the log holds for a record, in sequence order. */
    private fun storedContents(
        recordId: String = this.recordId,
    ): List<String?> = jdbc.sql(
        """
        select content_json from sync_snapshots
        where record_id = :recordId order by seq
        """.trimIndent(),
    )
        .param("recordId", recordId)
        .query(String::class.java)
        .list()

    /** Every stored row of this test's record, as JSON text. */
    private fun dumpedRows(): List<String?> = jdbc.sql(
        """
        select row_to_json(s)::text from sync_snapshots s
        where record_id = :recordId
        """.trimIndent(),
    ).param("recordId", recordId).query(String::class.java).list()

    private fun snapshotColumns(): List<String?> = jdbc.sql(
        """
        select column_name from information_schema.columns
        where table_name = 'sync_snapshots'
        """.trimIndent(),
    ).query(String::class.java).list()
}
