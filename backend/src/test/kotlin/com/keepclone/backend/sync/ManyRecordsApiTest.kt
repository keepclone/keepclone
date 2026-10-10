package com.keepclone.backend.sync

import com.keepclone.backend.support.APPLIED_EVERY_ROW
import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.http.HttpStatus
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.ObjectMapper
import java.util.UUID

/**
 * The most parameters one Postgres statement can carry: the wire protocol
 * counts them in an unsigned 16-bit field, and pgjdbc refuses a statement
 * with more before sending it.
 */
private const val STATEMENT_PARAMETER_LIMIT = 65_535

/**
 * Requests naming more ids or seqs than one statement can carry as
 * parameters, which is what a device owing that many records at once
 * sends (`backend/doc/architecture/persistence.md`).
 *
 * Every request names one more than [STATEMENT_PARAMETER_LIMIT], so it
 * would be refused on its list alone, before the account id is counted.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class ManyRecordsApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private val overLimit = STATEMENT_PARAMETER_LIMIT + 1
    private lateinit var device: String

    @BeforeEach
    fun setUp() {
        device = api.enrolNewAccount()
    }

    /**
     * A row of [kind]; a `checkpoint` here carries no `pulled_through_seq`,
     * so push refuses it on its shape and stores nothing for it.
     */
    private fun snapshotJson(
        recordId: String,
        clientChangeId: UUID,
        kind: String = "delta",
    ) = """{"client_change_id":"$clientChangeId","record_id":"$recordId",""" +
        """"content_json":"v","kind":"$kind"}"""

    private fun pushBody(rows: List<String>): String =
        rows.joinToString(",", """{"snapshots":[""", "]}")

    private fun pushOne(recordId: String): Long {
        val body = pushBody(listOf(snapshotJson(recordId, UUID.randomUUID())))
        return api.readJson(api.push(device, body))["last_seq"].asLong()
    }

    private fun deletedRecord(): String {
        val recordId = UUID.randomUUID().toString()
        pushOne(recordId)
        api.purgeRecord(device, recordId, APPLIED_EVERY_ROW)
        return recordId
    }

    private fun randomRecordIds(count: Int): List<String> =
        List(count) { UUID.randomUUID().toString() }

    @Test
    fun `a push of more records than a statement can bind is answered`() {
        // The tombstone query is asked about every record a push names,
        // malformed ones included. Malformed rows keep the push from
        // storing 65,536 records one by one, which is slow for a reason of
        // its own; the bound under test is in the one query that sees them
        // all.
        val malformed = randomRecordIds(overLimit)
            .map { snapshotJson(it, UUID.randomUUID(), kind = "checkpoint") }
        val storedChange = UUID.randomUUID()
        val stored = snapshotJson(UUID.randomUUID().toString(), storedChange)
        val deletedChange = UUID.randomUUID()
        val deleted = snapshotJson(deletedRecord(), deletedChange)

        val result = api.push(device, pushBody(malformed + stored + deleted))

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        val ack = api.readJson(result)
        assertThat(ack["seq_by_client_change_id"].propertyNames())
            .containsExactly(storedChange.toString())
        val reasons = ack["rejected"].values()
            .associate { it["client_change_id"].asString() to it["reason"] }
        assertThat(reasons).hasSize(overLimit + 1)
        assertThat(reasons[deletedChange.toString()]?.asString())
            .isEqualTo("record_deleted")
        assertThat(reasons.values.count {
            it.asString() == "pulled_through_seq_missing"
        }).isEqualTo(overLimit)
    }

    @Test
    fun `a fetch of more records than a statement can bind answers alike`() {
        val edited = UUID.randomUUID().toString()
        pushOne(edited)
        pushOne(edited)
        val held = listOf(edited, deletedRecord(), UUID.randomUUID().toString())
        pushOne(held[2])
        val small = api.readJson(api.fetchRecords(device, held))
        val ids = randomRecordIds(overLimit - held.size).toMutableList()
        ids.add(0, held[0])
        ids.add(ids.size / 2, held[1])
        ids.add(held[2])

        val result = api.fetchRecords(device, ids)

        // The same rows in the same order, and the same figures, as the
        // fetch that named only the records the account holds.
        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(small["snapshots"]).hasSize(4)
        assertThat(small["storage_by_record_id"].size()).isEqualTo(3)
        assertThat(api.readJson(result)).isEqualTo(small)
    }

    @Test
    fun `a purge of more seqs than a statement can bind keeps each newest`() {
        val edited = UUID.randomUUID().toString()
        val older = pushOne(edited)
        val newest = pushOne(edited)
        val single = UUID.randomUUID().toString()
        val only = pushOne(single)
        val seqs = (1L..overLimit.toLong()).toList()

        val result = api.purgeSnapshots(device, seqs)

        // Every seq the account holds is named; only the one that is not
        // its record's newest goes.
        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(api.readJson(result)["purged_count"].asInt()).isEqualTo(1)
        val left = api.fetchRecords(device, listOf(edited, single))
        val leftSeqs = api.readJson(left)["snapshots"].values()
            .map { it["seq"].asLong() }
        assertThat(leftSeqs).containsExactly(newest, only)
        assertThat(leftSeqs).doesNotContain(older)
    }
}
