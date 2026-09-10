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
import org.springframework.http.HttpStatus
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.util.UUID

/**
 * Exercises the loop the client actually performs: one account, two devices,
 * push from one and pull from the other.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class SyncApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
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

    private fun newAccountDevice(): String = api.enrolNewAccount("device-x")

    /**
     * Distinguishable payloads, so a chain and a sibling's write can be told
     * apart in the log.
     */
    private val editedOnce = """{\"v\":\"2\"}"""
    private val editedTwice = """{\"v\":\"3\"}"""
    private val siblingEdit = """{\"v\":\"b\"}"""

    private fun pushBody(
        recordId: String,
        clientChangeId: UUID = UUID.randomUUID(),
        contentJson: String = """{\"document\":\"v1\"}""",
    ) = """
        {
          "snapshots": [
            {"client_change_id": "$clientChangeId", "record_id": "$recordId",
             "content_json": "$contentJson"}
          ]
        }
    """.trimIndent()

    private fun push(token: String, recordId: String, contentJson: String) =
        api.readJson(api.push(token, pushBody(recordId, contentJson = contentJson)))

    /** One snapshot as it appears inside a batch body. */
    private fun snapshotJson(
        recordId: String,
        clientChangeId: UUID,
        contentJson: String = """{\"document\":\"v1\"}""",
    ) = """
        {"client_change_id": "$clientChangeId", "record_id": "$recordId",
         "content_json": "$contentJson"}
    """.trimIndent()

    /**
     * A batch body, optionally naming what each record is superseding.
     *
     * The claim is left out entirely when the map is empty, which is what an
     * old client's request looks like on the wire.
     */
    private fun batchBody(
        vararg snapshots: String,
        expectedSeqByRecordId: Map<String, Long> = emptyMap(),
    ): String {
        val claims = expectedSeqByRecordId.entries.joinToString(",") {
            """"${it.key}": ${it.value}"""
        }
        val expectation = if (claims.isEmpty()) {
            ""
        } else {
            ""","expected_seq_by_record_id":{$claims}"""
        }
        val rows = snapshots.joinToString(",")
        return """{"snapshots": [$rows]$expectation}"""
    }

    /** The sequence a single-snapshot push was given. */
    private fun seqOf(ack: JsonNode, clientChangeId: UUID): Long =
        ack["seq_by_client_change_id"][clientChangeId.toString()].asLong()

    /** Pushes one version of [recordId] and says where it landed. */
    private fun pushVersion(
        token: String,
        recordId: String,
        contentJson: String = """{\"document\":\"v1\"}""",
    ): Long {
        val clientChangeId = UUID.randomUUID()
        val ack = api.readJson(
            api.push(token, pushBody(recordId, clientChangeId, contentJson)),
        )
        return seqOf(ack, clientChangeId)
    }

    private fun pulledSnapshots(token: String, cursor: String? = null) =
        api.readJson(api.pull(token, cursor))["snapshots"]

    @Test
    fun `push reports the sequence range it occupied`() {
        val recordId = UUID.randomUUID().toString()
        val clientChangeId = UUID.randomUUID()

        val result = api.push(deviceA, pushBody(recordId, clientChangeId))

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        val body = api.readJson(result)
        val seq = body["seq_by_client_change_id"][clientChangeId.toString()].asLong()
        assertThat(seq).isPositive()
        assertThat(body["first_seq"].asLong()).isEqualTo(seq)
        assertThat(body["last_seq"].asLong()).isEqualTo(seq)
    }

    @Test
    fun `another device pulls what was pushed`() {
        val recordId = UUID.randomUUID().toString()
        api.push(deviceA, pushBody(recordId))

        val snapshots = pulledSnapshots(deviceB)

        assertThat(snapshots).hasSize(1)
        assertThat(snapshots[0]["record_id"].asString()).isEqualTo(recordId)
        assertThat(snapshots[0]["content_json"].asString()).isEqualTo("""{"document":"v1"}""")
        assertThat(snapshots[0]["deleted"].asBoolean()).isFalse()
    }

    @Test
    fun `a pulled version says which change it was pushed as`() {
        // A client names the version an edit was based on by its change id,
        // so a device can only recognise a parent if the pull says which
        // version is which.
        val recordId = UUID.randomUUID().toString()
        val clientChangeId = UUID.randomUUID()
        api.push(deviceA, pushBody(recordId, clientChangeId))

        val snapshots = pulledSnapshots(deviceB)

        assertThat(snapshots[0]["client_change_id"].asString())
            .isEqualTo(clientChangeId.toString())
    }

    @Test
    fun `a record fetched by id says which change it was pushed as`() {
        // The same answer either way in: a record applies identically
        // whether it arrived by cursor scan or by id.
        val recordId = UUID.randomUUID().toString()
        val clientChangeId = UUID.randomUUID()
        api.push(deviceA, pushBody(recordId, clientChangeId))

        val result = api.readJson(api.fetchRecords(deviceB, listOf(recordId)))

        assertThat(result["snapshots"][0]["client_change_id"].asString())
            .isEqualTo(clientChangeId.toString())
    }

    @Test
    fun `a pull includes the caller's own writes`() {
        // The log records no device, so the server cannot filter them out.
        // Suppressing the echo is the client's job, using the sequences the
        // ack handed back.
        val recordId = UUID.randomUUID().toString()
        val clientChangeId = UUID.randomUUID()
        val ack = api.readJson(api.push(deviceA, pushBody(recordId, clientChangeId)))

        val snapshots = pulledSnapshots(deviceA)

        assertThat(snapshots).hasSize(1)
        assertThat(snapshots[0]["seq"].asLong())
            .isEqualTo(ack["seq_by_client_change_id"][clientChangeId.toString()].asLong())
    }

    @Test
    fun `a caught-up device sees its push start exactly at its cursor`() {
        // This contiguity is what lets a client skip its own writes without
        // downloading them: firstSeq == cursor + 1 proves nobody interleaved.
        val cursor = api.readJson(api.pull(deviceA))["next_cursor"]["value"].asString().toLong()

        val ack = api.readJson(api.push(deviceA, pushBody(UUID.randomUUID().toString())))

        assertThat(ack["first_seq"].asLong()).isEqualTo(cursor + 1)
    }

    @Test
    fun `an interleaved write breaks the caller's contiguity`() {
        val cursor = api.readJson(api.pull(deviceA))["next_cursor"]["value"].asString().toLong()
        api.push(deviceB, pushBody(UUID.randomUUID().toString()))

        val ack = api.readJson(api.push(deviceA, pushBody(UUID.randomUUID().toString())))

        // A cannot jump its cursor here; the gap is B's snapshot, which A
        // still has to fetch.
        assertThat(ack["first_seq"].asLong()).isGreaterThan(cursor + 1)
    }

    @Test
    fun `pulling with the returned cursor yields nothing new`() {
        api.push(deviceA, pushBody(UUID.randomUUID().toString()))
        val cursor = api.readJson(api.pull(deviceB))["next_cursor"]["value"].asString()

        assertThat(pulledSnapshots(deviceB, cursor)).isEmpty()
    }

    @Test
    fun `a cursor picks up only what arrived after it`() {
        api.push(deviceA, pushBody(UUID.randomUUID().toString()))
        val cursor = api.readJson(api.pull(deviceB))["next_cursor"]["value"].asString()
        val secondNoteId = UUID.randomUUID().toString()
        api.push(deviceA, pushBody(secondNoteId))

        val snapshots = pulledSnapshots(deviceB, cursor)

        assertThat(snapshots).hasSize(1)
        assertThat(snapshots[0]["record_id"].asString()).isEqualTo(secondNoteId)
    }

    @Test
    fun `a replayed push stores nothing new and consumes no sequence`() {
        val body = pushBody(UUID.randomUUID().toString())
        val firstAck = api.readJson(api.push(deviceA, body))

        val secondAck = api.readJson(api.push(deviceA, body))

        assertThat(secondAck["seq_by_client_change_id"])
            .isEqualTo(firstAck["seq_by_client_change_id"])
        // Nothing new was allocated, so the range is absent rather than a
        // number the client would wrongly treat as fresh.
        assertThat(secondAck.has("first_seq")).isFalse()
        assertThat(pulledSnapshots(deviceB)).hasSize(1)
    }

    @Test
    fun `a replay leaves no hole in the sequence`() {
        val body = pushBody(UUID.randomUUID().toString())
        val first = api.readJson(api.push(deviceA, body))["first_seq"].asLong()
        api.push(deviceA, body)

        val next = api.readJson(api.push(deviceA, pushBody(UUID.randomUUID().toString())))

        assertThat(next["first_seq"].asLong()).isEqualTo(first + 1)
    }

    @Test
    fun `an account never sees another account's snapshots`() {
        api.push(deviceA, pushBody(UUID.randomUUID().toString()))
        val stranger = newAccountDevice()

        assertThat(pulledSnapshots(stranger)).isEmpty()
    }

    @Test
    fun `each account numbers its sequence from its own start`() {
        // A shared sequence would leak how much other accounts are writing.
        api.push(deviceA, pushBody(UUID.randomUUID().toString()))
        api.push(deviceA, pushBody(UUID.randomUUID().toString()))
        val stranger = newAccountDevice()

        val ack = api.readJson(api.push(stranger, pushBody(UUID.randomUUID().toString())))

        assertThat(ack["first_seq"].asLong()).isEqualTo(1)
    }

    @Test
    fun `later snapshots for one note are delivered in order`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, """{\"v\":\"1\"}""")
        push(deviceA, recordId, """{\"v\":\"2\"}""")

        val snapshots = pulledSnapshots(deviceB)

        // Ordering is what makes last-write-wins meaningful on the client:
        // applying these in sequence must end on the newest snapshot.
        assertThat(snapshots).hasSize(2)
        assertThat(snapshots[0]["content_json"].asString()).isEqualTo("""{"v":"1"}""")
        assertThat(snapshots[1]["content_json"].asString()).isEqualTo("""{"v":"2"}""")
    }

    @Test
    fun `purging a note removes its versions and announces a tombstone`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, """{\"v\":\"1\"}""")
        push(deviceA, recordId, """{\"v\":\"2\"}""")

        val purge = api.readJson(api.purgeRecord(deviceA, recordId))

        assertThat(purge["purged_count"].asInt()).isEqualTo(2)
        val snapshots = pulledSnapshots(deviceB)
        assertThat(snapshots).hasSize(1)
        assertThat(snapshots[0]["deleted"].asBoolean()).isTrue()
        assertThat(snapshots[0]["record_id"].asString()).isEqualTo(recordId)
        // A tombstone has no content, and null fields are omitted, so the
        // client must branch on `deleted` rather than on the key existing.
        assertThat(snapshots[0].has("content_json")).isFalse()
    }

    @Test
    fun `purging is idempotent`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, """{\"v\":\"1\"}""")
        api.purgeRecord(deviceA, recordId)

        val second = api.readJson(api.purgeRecord(deviceA, recordId))

        // The tombstone from the first purge must not be re-purged into a
        // second tombstone, or every retry would add a row.
        assertThat(second["purged_count"].asInt()).isEqualTo(0)
        assertThat(pulledSnapshots(deviceB)).hasSize(1)
    }

    @Test
    fun `purging another account's note deletes nothing`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, """{\"v\":\"1\"}""")
        val stranger = newAccountDevice()

        val result = api.readJson(api.purgeRecord(stranger, recordId))

        assertThat(result["purged_count"].asInt()).isEqualTo(0)
        assertThat(pulledSnapshots(deviceB)).hasSize(1)
    }

    @Test
    fun `sequences are not reused after a purge`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, """{\"v\":\"1\"}""")
        api.purgeRecord(deviceA, recordId)
        val highest = api.readJson(api.pull(deviceB))["next_cursor"]["value"].asString().toLong()

        val ack = api.readJson(api.push(deviceA, pushBody(UUID.randomUUID().toString())))

        // max(seq)+1 would walk backwards here and hand out a number a
        // device has already seen.
        assertThat(ack["first_seq"].asLong()).isGreaterThan(highest)
    }

    @Test
    fun `purging snapshots drops the versions it was given`() {
        val recordId = UUID.randomUUID().toString()
        val first = push(deviceA, recordId, """{\"v\":\"1\"}""")["first_seq"].asLong()
        push(deviceA, recordId, """{\"v\":\"2\"}""")

        val result = api.readJson(api.purgeSnapshots(deviceA, listOf(first)))

        assertThat(result["purged_count"].asInt()).isEqualTo(1)
        val snapshots = pulledSnapshots(deviceB)
        assertThat(snapshots).hasSize(1)
        assertThat(snapshots[0]["content_json"].asString()).isEqualTo("""{"v":"2"}""")
    }

    @Test
    fun `purging snapshots refuses to drop a note's newest version`() {
        val recordId = UUID.randomUUID().toString()
        val first = push(deviceA, recordId, """{\"v\":\"1\"}""")["first_seq"].asLong()
        val latest = push(deviceA, recordId, """{\"v\":\"2\"}""")["first_seq"].asLong()

        val result = api.readJson(api.purgeSnapshots(deviceA, listOf(first, latest)))

        // The rail holds for the valid part of the request too: the old
        // version goes, the live content stays.
        assertThat(result["purged_count"].asInt()).isEqualTo(1)
        val snapshots = pulledSnapshots(deviceB)
        assertThat(snapshots).hasSize(1)
        assertThat(snapshots[0]["seq"].asLong()).isEqualTo(latest)
    }

    @Test
    fun `purging snapshots cannot reach another account`() {
        val recordId = UUID.randomUUID().toString()
        val first = push(deviceA, recordId, """{\"v\":\"1\"}""")["first_seq"].asLong()
        push(deviceA, recordId, """{\"v\":\"2\"}""")
        val stranger = newAccountDevice()

        val result = api.readJson(api.purgeSnapshots(stranger, listOf(first)))

        assertThat(result["purged_count"].asInt()).isEqualTo(0)
        assertThat(pulledSnapshots(deviceB)).hasSize(2)
    }

    @Test
    fun `records can be fetched by id without a cursor scan`() {
        // Bootstrap needs this: a fresh device derives its settings record id
        // and fetches it directly rather than decrypting the whole account.
        val wanted = UUID.randomUUID().toString()
        push(deviceA, wanted, "{}")
        push(deviceA, UUID.randomUUID().toString(), "{}")

        val result = api.readJson(api.fetchRecords(deviceB, listOf(wanted)))

        assertThat(result["snapshots"]).hasSize(1)
        assertThat(result["snapshots"][0]["record_id"].asString()).isEqualTo(wanted)
    }

    @Test
    fun `fetching by id returns only the newest version`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "one")
        push(deviceA, recordId, "two")

        val result = api.readJson(api.fetchRecords(deviceB, listOf(recordId)))

        assertThat(result["snapshots"]).hasSize(1)
        assertThat(result["snapshots"][0]["content_json"].asString()).isEqualTo("two")
    }

    @Test
    fun `fetching by id cannot reach another account`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "{}")
        val stranger = newAccountDevice()

        val result = api.readJson(api.fetchRecords(stranger, listOf(recordId)))

        assertThat(result["snapshots"]).isEmpty()
    }

    @Test
    fun `fetching by id says what each record's history costs`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "one")
        push(deviceA, recordId, "three")

        val result = api.readJson(api.fetchRecords(deviceB, listOf(recordId)))

        // Every version the record holds, not the one version this call
        // returns: the figure is about the history the answer leaves out.
        val figures = result["storage_by_record_id"][recordId]
        assertThat(figures["snapshot_count"].asLong()).isEqualTo(2)
        assertThat(figures["content_bytes"].asLong()).isEqualTo(8)
    }

    @Test
    fun `a record left holding only a tombstone costs nothing`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "gone")
        api.purgeRecord(deviceA, recordId)

        val result = api.readJson(api.fetchRecords(deviceB, listOf(recordId)))

        // The record is still there and still answered for -- a tombstone is
        // a fact about it, not a version of it, so it is counted as neither
        // a snapshot nor a byte.
        assertThat(result["snapshots"][0]["deleted"].asBoolean()).isTrue()
        val figures = result["storage_by_record_id"][recordId]
        assertThat(figures["snapshot_count"].asLong()).isZero()
        assertThat(figures["content_bytes"].asLong()).isZero()
    }

    @Test
    fun `a record the account does not hold appears in neither answer`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "one")
        val stranger = newAccountDevice()

        val result = api.readJson(api.fetchRecords(stranger, listOf(recordId)))

        // The keys of the map are exactly the records the answer carries, so
        // a client can put the two side by side without reconciling them --
        // and a record belonging to somebody else is in neither.
        assertThat(result["snapshots"]).isEmpty()
        assertThat(result["storage_by_record_id"]).isEmpty()
    }

    @Test
    fun `a pull carries no storage figures at all`() {
        push(deviceA, UUID.randomUUID().toString(), "one")

        val pulled = api.readJson(api.pull(deviceB))

        // Absent from the JSON rather than present and null. Asserted on the
        // response body for that reason: a deserialized DTO would hold null
        // either way, and what is being pinned is that a pull answers exactly
        // as it did before this field existed.
        assertThat(pulled["snapshots"]).hasSize(1)
        assertThat(pulled.has("storage_by_record_id")).isFalse()
    }

    @Test
    fun `an empty push is accepted`() {
        val result = api.push(deviceA, """{"snapshots":[]}""")

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(api.readJson(result)["seq_by_client_change_id"]).isEmpty()
    }

    @Test
    fun `a snapshot at the size ceiling is stored whole`() {
        // Plain ASCII, so the character count the cap measures is also the
        // byte count and nothing is escaped into a different length.
        val atCeiling = "x".repeat(1_048_576)
        val recordId = UUID.randomUUID().toString()
        val body = pushBody(recordId, contentJson = atCeiling)

        val result = api.push(deviceA, body)

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        // The cap must refuse, never truncate: the server has no idea what
        // it is holding, so a shortened envelope would decrypt to nothing.
        assertThat(pulledSnapshots(deviceB)[0]["content_json"].asString())
            .isEqualTo(atCeiling)
    }

    @Test
    fun `a snapshot one character over the ceiling is refused`() {
        // The log takes a row per version with no limit on versions, so this
        // is the blob that decides whether the server is free storage.
        val overCeiling = "x".repeat(1_048_577)
        val recordId = UUID.randomUUID().toString()
        val body = pushBody(recordId, contentJson = overCeiling)

        val result = api.push(deviceA, body)

        // 200 with the refusal named, not a 400: part of a push can succeed,
        // and a refused record must not take the batch with it.
        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        val rejected = api.readJson(result)["rejected"]
        // Naming the field is what lets a client tell an oversized snapshot
        // apart from a malformed record id, which is refused the same way.
        assertThat(rejected).hasSize(1)
        assertThat(rejected[0]["field"].asString()).isEqualTo("contentJson")
        assertThat(rejected[0]["reason"].asString()).isEqualTo("content_too_large")
        assertThat(pulledSnapshots(deviceB)).isEmpty()
    }

    @Test
    fun `an empty snapshot is refused`() {
        // The rule that used to be `@NotBlank` at the binding edge: an
        // envelope with nothing in it decrypts to nothing on every sibling.
        val result = api.push(deviceA, pushBody(UUID.randomUUID().toString(), contentJson = ""))

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(api.readJson(result)["rejected"][0]["reason"].asString())
            .isEqualTo("content_blank")
        assertThat(pulledSnapshots(deviceB)).isEmpty()
    }

    @Test
    fun `a push whose record id is not a v4 uuid is rejected`() {
        // Uniformity, not tidiness: every record id looks alike so that none
        // of them is a landmark in a dump. A bare-hex id -- what the derived
        // settings id used to be -- is the case this guards.
        val bareHex = UUID.randomUUID().toString().replace("-", "")

        val result = api.push(deviceA, pushBody(bareHex))

        assertThat(api.readJson(result)["rejected"][0]["reason"].asString())
            .isEqualTo("record_id_malformed")
        assertThat(pulledSnapshots(deviceB)).isEmpty()
    }

    @Test
    fun `a record id carrying the wrong uuid version is rejected`() {
        // A v1 uuid parses fine and is the right length, so only the version
        // nibble separates it from every other id on the account.
        val versionOne = "0e2b1c9a-5f3d-1a4b-8c7e-6d5f4a3b2c1d"

        val result = api.push(deviceA, pushBody(versionOne))

        assertThat(api.readJson(result)["rejected"][0]["field"].asString())
            .isEqualTo("recordId")
        assertThat(pulledSnapshots(deviceB)).isEmpty()
    }

    @Test
    fun `a refused record leaves every other record of the batch stored`() {
        // The case per-record atomicity exists for: one snapshot the server
        // will never accept used to refuse the whole request, so it blocked
        // every other record's delivery for as long as the client retried.
        val first = UUID.randomUUID().toString()
        val second = UUID.randomUUID().toString()
        val oversized = UUID.randomUUID().toString()
        val refusedChange = UUID.randomUUID()
        val body = batchBody(
            snapshotJson(first, UUID.randomUUID()),
            snapshotJson(oversized, refusedChange, contentJson = "x".repeat(1_048_577)),
            snapshotJson(second, UUID.randomUUID()),
        )

        val result = api.push(deviceA, body)

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        val ack = api.readJson(result)
        assertThat(ack["rejected"]).hasSize(1)
        assertThat(ack["rejected"][0]["client_change_id"].asString())
            .isEqualTo(refusedChange.toString())
        // The ack describes the stored groups only, so a client that deletes
        // what was acknowledged keeps exactly the refused row.
        assertThat(ack["seq_by_client_change_id"].has(refusedChange.toString())).isFalse()
        val delivered = mutableListOf<String>()
        for (snapshot in pulledSnapshots(deviceB)) {
            delivered += snapshot["record_id"].asString()
        }
        assertThat(delivered).containsExactly(first, second)
    }

    @Test
    fun `a refused record keeps its whole chain out of the log`() {
        // Storing the version that passes would leave a sibling pulling a
        // chain with a hole in it, which fork detection reads as an anomaly.
        val recordId = UUID.randomUUID().toString()
        val valid = UUID.randomUUID()
        val oversized = UUID.randomUUID()
        val body = batchBody(
            snapshotJson(recordId, valid),
            snapshotJson(recordId, oversized, contentJson = "x".repeat(1_048_577)),
        )

        val ack = api.readJson(api.push(deviceA, body))

        assertThat(ack["rejected"]).hasSize(2)
        assertThat(ack["seq_by_client_change_id"]).isEmpty()
        assertThat(pulledSnapshots(deviceB)).isEmpty()
        // The version that is fine on its own says so: it went down with its
        // record rather than for a fault of its own.
        val sibling = ack["rejected"].single { it["client_change_id"].asString() == valid.toString() }
        assertThat(sibling["reason"].asString()).isEqualTo("record_group_refused")
        assertThat(sibling.has("field")).isFalse()
    }

    @Test
    fun `a multi-snapshot batch receives its sequences in request order`() {
        // Request order becomes seq order, which is the order every device
        // applies in: reordering two versions of one record would let the
        // older one win everywhere. Refusing per record must not disturb it,
        // so another record sits between the two versions here.
        val recordId = UUID.randomUUID().toString()
        val other = UUID.randomUUID().toString()
        val firstVersion = UUID.randomUUID()
        val interleaved = UUID.randomUUID()
        val secondVersion = UUID.randomUUID()
        val body = batchBody(
            snapshotJson(recordId, firstVersion, contentJson = """{\"v\":\"1\"}"""),
            snapshotJson(other, interleaved),
            snapshotJson(recordId, secondVersion, contentJson = """{\"v\":\"2\"}"""),
        )

        val seqs = api.readJson(api.push(deviceA, body))["seq_by_client_change_id"]

        assertThat(seqs[firstVersion.toString()].asLong())
            .isLessThan(seqs[interleaved.toString()].asLong())
        assertThat(seqs[interleaved.toString()].asLong())
            .isLessThan(seqs[secondVersion.toString()].asLong())
    }

    @Test
    fun `replaying a partly refused push stores and allocates nothing new`() {
        val stored = UUID.randomUUID().toString()
        val oversized = UUID.randomUUID().toString()
        val body = batchBody(
            snapshotJson(stored, UUID.randomUUID()),
            snapshotJson(oversized, UUID.randomUUID(), contentJson = "x".repeat(1_048_577)),
        )
        val first = api.readJson(api.push(deviceA, body))

        val second = api.readJson(api.push(deviceA, body))

        assertThat(second["seq_by_client_change_id"])
            .isEqualTo(first["seq_by_client_change_id"])
        assertThat(second.has("first_seq")).isFalse()
        assertThat(second["rejected"]).hasSize(1)
        assertThat(pulledSnapshots(deviceB)).hasSize(1)
    }

    @Test
    fun `a push naming the record's newest version is stored`() {
        val recordId = UUID.randomUUID().toString()
        val head = pushVersion(deviceA, recordId)
        val edit = UUID.randomUUID()

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(recordId, edit, editedOnce),
                    expectedSeqByRecordId = mapOf(recordId to head),
                ),
            ),
        )

        assertThat(ack["rejected"]).isEmpty()
        assertThat(seqOf(ack, edit)).isGreaterThan(head)
    }

    @Test
    fun `a push naming a version another device replaced is refused`() {
        // The race the check exists for: A pulled, B pushed in the gap, and
        // A is about to overwrite a version it never saw.
        val recordId = UUID.randomUUID().toString()
        val whatAsaw = pushVersion(deviceA, recordId)
        pushVersion(deviceB, recordId, siblingEdit)

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(recordId, UUID.randomUUID(), editedOnce),
                    expectedSeqByRecordId = mapOf(recordId to whatAsaw),
                ),
            ),
        )

        assertThat(ack["rejected"]).hasSize(1)
        assertThat(ack["rejected"][0]["reason"].asString())
            .isEqualTo("record_version_moved")
        // No field is named: what was refused is where the group would sit
        // in the log, not anything in its bytes.
        assertThat(ack["rejected"][0].has("field")).isFalse()
        assertThat(ack["seq_by_client_change_id"]).isEmpty()
    }

    @Test
    fun `a record refused for racing takes its whole chain with it`() {
        // A device that edited offline pushes a chain. Storing part of it
        // would put the local branch on the account's copy anyway, which is
        // the thing per-record atomicity exists to prevent.
        val recordId = UUID.randomUUID().toString()
        val whatAsaw = pushVersion(deviceA, recordId)
        pushVersion(deviceB, recordId, siblingEdit)
        val first = UUID.randomUUID()
        val second = UUID.randomUUID()

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(recordId, first, editedOnce),
                    snapshotJson(recordId, second, editedTwice),
                    expectedSeqByRecordId = mapOf(recordId to whatAsaw),
                ),
            ),
        )

        assertThat(ack["rejected"]).hasSize(2)
        assertThat(ack["rejected"][0]["reason"].asString())
            .isEqualTo("record_version_moved")
        assertThat(ack["rejected"][1]["reason"].asString())
            .isEqualTo("record_version_moved")
        assertThat(ack["seq_by_client_change_id"]).isEmpty()
    }

    @Test
    fun `a record refused for racing leaves the rest of the batch stored`() {
        val raced = UUID.randomUUID().toString()
        val other = UUID.randomUUID().toString()
        val whatAsaw = pushVersion(deviceA, raced)
        pushVersion(deviceB, raced, siblingEdit)
        val kept = UUID.randomUUID()

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(raced, UUID.randomUUID(), editedOnce),
                    snapshotJson(other, kept),
                    expectedSeqByRecordId =
                        mapOf(raced to whatAsaw, other to 0),
                ),
            ),
        )

        assertThat(ack["rejected"]).hasSize(1)
        assertThat(seqOf(ack, kept)).isPositive()
    }

    @Test
    fun `a record's first version names zero and is stored`() {
        // Zero is the position before the first sequence, so a root and an
        // existing record go through one comparison.
        val recordId = UUID.randomUUID().toString()
        val root = UUID.randomUUID()

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(recordId, root),
                    expectedSeqByRecordId = mapOf(recordId to 0),
                ),
            ),
        )

        assertThat(ack["rejected"]).isEmpty()
        assertThat(seqOf(ack, root)).isPositive()
    }

    @Test
    fun `naming zero for a record that already has a version is refused`() {
        // A device that minted a record id another device has already
        // pushed under, or one whose local state was rebuilt.
        val recordId = UUID.randomUUID().toString()
        pushVersion(deviceB, recordId)

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(recordId, UUID.randomUUID(), editedOnce),
                    expectedSeqByRecordId = mapOf(recordId to 0),
                ),
            ),
        )

        assertThat(ack["rejected"][0]["reason"].asString())
            .isEqualTo("record_version_moved")
    }

    @Test
    fun `a device's own chain is stored in one batch`() {
        // The batch's own versions are excluded from the comparison, so the
        // second and third rows are not refused for the first one landing.
        val recordId = UUID.randomUUID().toString()
        val head = pushVersion(deviceA, recordId)
        val second = UUID.randomUUID()
        val third = UUID.randomUUID()

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(recordId, second, editedOnce),
                    snapshotJson(recordId, third, editedTwice),
                    expectedSeqByRecordId = mapOf(recordId to head),
                ),
            ),
        )

        assertThat(ack["rejected"]).isEmpty()
        assertThat(seqOf(ack, second)).isLessThan(seqOf(ack, third))
    }

    @Test
    fun `a push replayed after its ack was lost is still stored`() {
        // The trap this design is shaped around: after the first attempt the
        // record's newest version is *above* the expectation the retry names,
        // and only excluding the batch's own change ids keeps idempotency.
        val recordId = UUID.randomUUID().toString()
        val head = pushVersion(deviceA, recordId)
        val body = batchBody(
            snapshotJson(recordId, UUID.randomUUID(), editedOnce),
            expectedSeqByRecordId = mapOf(recordId to head),
        )
        val first = api.readJson(api.push(deviceA, body))

        val second = api.readJson(api.push(deviceA, body))

        assertThat(second["rejected"]).isEmpty()
        assertThat(second["seq_by_client_change_id"])
            .isEqualTo(first["seq_by_client_change_id"])
        assertThat(second.has("first_seq")).isFalse()
    }

    @Test
    fun `replaying a partly stored batch names the same expectations`() {
        // Half the batch landed, so a retry meets versions of its own above
        // one expectation and nothing above the other.
        val stored = UUID.randomUUID().toString()
        val oversized = UUID.randomUUID().toString()
        val body = batchBody(
            snapshotJson(stored, UUID.randomUUID()),
            snapshotJson(oversized, UUID.randomUUID(), "x".repeat(1_048_577)),
            expectedSeqByRecordId = mapOf(stored to 0, oversized to 0),
        )
        val first = api.readJson(api.push(deviceA, body))

        val second = api.readJson(api.push(deviceA, body))

        assertThat(second["seq_by_client_change_id"])
            .isEqualTo(first["seq_by_client_change_id"])
        assertThat(second.has("first_seq")).isFalse()
        // Still the oversized snapshot, and still for its own fault.
        assertThat(second["rejected"]).hasSize(1)
        assertThat(second["rejected"][0]["reason"].asString())
            .isEqualTo("content_too_large")
    }

    @Test
    fun `a push that names no expectation is checked against nothing`() {
        // What a build predating the field sends. It must push exactly as it
        // did before, or the field would not be additive.
        val recordId = UUID.randomUUID().toString()
        pushVersion(deviceB, recordId)
        val edit = UUID.randomUUID()

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(snapshotJson(recordId, edit, editedOnce)),
            ),
        )

        assertThat(ack["rejected"]).isEmpty()
        assertThat(seqOf(ack, edit)).isPositive()
    }

    @Test
    fun `a tombstone does not refuse a push that follows it`() {
        // A tombstone is not a version of the record's content. Counting one
        // would refuse an edit from a device that has not pulled the
        // deletion yet -- and that edit is then dropped outright when the
        // tombstone arrives, which is a silent loss.
        val recordId = UUID.randomUUID().toString()
        val whatAsaw = pushVersion(deviceA, recordId)
        api.purgeRecord(deviceB, recordId)

        val ack = api.readJson(
            api.push(
                deviceA,
                batchBody(
                    snapshotJson(recordId, UUID.randomUUID(), editedOnce),
                    expectedSeqByRecordId = mapOf(recordId to whatAsaw),
                ),
            ),
        )

        assertThat(ack["rejected"]).isEmpty()
    }

    @Test
    fun `a purge still reaches a record id the push rule would refuse`() {
        // Reads and purges stay permissive on purpose. A record already in a
        // log under a legacy id has to remain removable, or the rule would
        // strand exactly the rows it exists to keep out.
        val result = api.purgeRecord(deviceA, "legacy-id-shape")

        assertThat(result.response.status)
            .isNotEqualTo(HttpStatus.BAD_REQUEST.value())
    }

    @Test
    fun `sync requires a token`() {
        val result = api.postJson("/sync/pull", """{"cursor":{"value":null}}""", token = null)

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `an unknown token is rejected`() {
        val result =
            api.postJson("/sync/pull", """{"cursor":{"value":null}}""", token = "not-a-token")

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }
}
