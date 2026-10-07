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

    private fun pushBody(
        recordId: String,
        clientChangeId: UUID = UUID.randomUUID(),
        contentJson: String = """{\"document\":\"v1\"}""",
    ) = """
        {
          "snapshots": [
            {"client_change_id": "$clientChangeId", "record_id": "$recordId",
             "content_json": "$contentJson", "kind": "delta"}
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
         "content_json": "$contentJson", "kind": "delta"}
    """.trimIndent()

    /** A batch body carrying [snapshots] in order. */
    private fun batchBody(vararg snapshots: String): String =
        """{"snapshots": [${snapshots.joinToString(",")}]}"""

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
        // A device whose push ack was lost recognises its own row by change
        // id when the pull brings it back.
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
        val newest = push(deviceA, recordId, """{\"v\":\"2\"}""")["last_seq"].asLong()

        val purge = api.readJson(api.purgeRecord(deviceA, recordId, newest))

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
        val seq = push(deviceA, recordId, """{\"v\":\"1\"}""")["last_seq"].asLong()
        api.purgeRecord(deviceA, recordId, seq)
        val highest = api.readJson(api.pull(deviceB))["next_cursor"]["value"].asString()

        val second = api.purgeRecord(deviceA, recordId, seq)

        // The tombstone from the first purge must not be re-purged into a
        // second tombstone, or every retry would add a row; nor is it a
        // newer row that refuses the retry, which a device whose answer was
        // lost sends with the same seq.
        assertThat(second.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(api.readJson(second)["purged_count"].asInt()).isEqualTo(0)
        assertThat(pulledSnapshots(deviceB, "0")).hasSize(1)
        assertThat(pulledSnapshots(deviceB, highest)).isEmpty()
    }

    @Test
    fun `purging another account's note deletes nothing`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, """{\"v\":\"1\"}""")
        val stranger = newAccountDevice()

        val result =
            api.readJson(api.purgeRecord(stranger, recordId, APPLIED_EVERY_ROW))

        assertThat(result["purged_count"].asInt()).isEqualTo(0)
        assertThat(pulledSnapshots(deviceB)).hasSize(1)
    }

    @Test
    fun `sequences are not reused after a purge`() {
        val recordId = UUID.randomUUID().toString()
        val seq = push(deviceA, recordId, """{\"v\":\"1\"}""")["last_seq"].asLong()
        api.purgeRecord(deviceA, recordId, seq)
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
    fun `fetching a record of deltas alone returns every row in order`() {
        // Deltas alone are only a record together: without a checkpoint
        // there is no single row a fresh device could start from.
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "one")
        push(deviceA, recordId, "two")

        val result = api.readJson(api.fetchRecords(deviceB, listOf(recordId)))

        assertThat(result["snapshots"]).hasSize(2)
        val contents = result["snapshots"].values()
            .map { it["content_json"].asString() }
        assertThat(contents).containsExactly("one", "two")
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
        val seq = push(deviceA, recordId, "gone")["last_seq"].asLong()
        api.purgeRecord(deviceA, recordId, seq)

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
        // Storing the row that passes would leave a sibling importing a
        // delta whose predecessor never arrives.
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

    /** A record pushed once and then purged: its tombstone alone is left. */
    private fun purgedRecord(clientChangeId: UUID = UUID.randomUUID()): String {
        val recordId = UUID.randomUUID().toString()
        val ack = api.readJson(api.push(deviceA, pushBody(recordId, clientChangeId)))
        api.purgeRecord(deviceA, recordId, ack["last_seq"].asLong())
        return recordId
    }

    @Test
    fun `a push for a record the account deleted is refused and the rest is stored`() {
        val purged = purgedRecord()
        val other = UUID.randomUUID().toString()
        val stored = UUID.randomUUID()
        val firstEdit = UUID.randomUUID()
        val secondEdit = UUID.randomUUID()
        val body = batchBody(
            snapshotJson(purged, firstEdit),
            snapshotJson(other, stored),
            snapshotJson(purged, secondEdit),
        )

        val result = api.push(deviceB, body)

        // A 200: the refusal is per record, and the edit is still owed on
        // the device, which pulls and finds the tombstone.
        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        val ack = api.readJson(result)
        val refused = ack["rejected"].values().map {
            it["client_change_id"].asString() to it["reason"].asString()
        }
        assertThat(refused).containsExactlyInAnyOrder(
            firstEdit.toString() to "record_deleted",
            secondEdit.toString() to "record_deleted",
        )
        assertThat(ack["rejected"].values().none { it.has("field") }).isTrue()
        val seqs = ack["seq_by_client_change_id"]
        assertThat(seqs.propertyNames()).containsExactly(stored.toString())
        assertThat(ack["first_seq"].asLong()).isEqualTo(seqs[stored.toString()].asLong())
        assertThat(ack["last_seq"].asLong()).isEqualTo(seqs[stored.toString()].asLong())
    }

    @Test
    fun `a record the account deleted holds its tombstone alone after a refused push`() {
        val purged = purgedRecord()

        api.push(deviceB, pushBody(purged))

        // What a sibling would otherwise import into a note it cannot read.
        val rows = pulledSnapshots(deviceA, "0").values()
            .filter { it["record_id"].asString() == purged }
        assertThat(rows).hasSize(1)
        assertThat(rows[0]["deleted"].asBoolean()).isTrue()
    }

    @Test
    fun `a change stored before the purge and replayed after it is refused`() {
        // The purge deleted the row, so the replay is no longer one: it is
        // an edit for a deleted record like any other.
        val clientChangeId = UUID.randomUUID()
        val purged = purgedRecord(clientChangeId)

        val ack = api.readJson(api.push(deviceA, pushBody(purged, clientChangeId)))

        assertThat(ack["rejected"]).hasSize(1)
        assertThat(ack["rejected"][0]["reason"].asString()).isEqualTo("record_deleted")
        assertThat(ack["seq_by_client_change_id"]).isEmpty()
        val rows = pulledSnapshots(deviceB, "0").values()
            .filter { it["record_id"].asString() == purged }
        assertThat(rows.map { it["deleted"].asBoolean() }).containsExactly(true)
    }

    @Test
    fun `a purge still reaches a record id the push rule would refuse`() {
        // Reads and purges stay permissive on purpose. A record already in a
        // log under a legacy id has to remain removable, or the rule would
        // strand exactly the rows it exists to keep out.
        val result = api.purgeRecord(deviceA, "legacy-id-shape", 0)

        assertThat(result.response.status)
            .isNotEqualTo(HttpStatus.BAD_REQUEST.value())
    }

    // ---- a delete over a change its device never applied ----------------

    /** A record with two rows, the newest pushed by [deviceB]; both seqs. */
    private fun aRecordDeviceBChangedLast(recordId: String): Pair<Long, Long> {
        val older = push(deviceA, recordId, "trashed")["last_seq"].asLong()
        val newer = push(deviceB, recordId, "restored")["last_seq"].asLong()
        return older to newer
    }

    @Test
    fun `a delete naming a seq below a live row is refused and drops nothing`() {
        val recordId = UUID.randomUUID().toString()
        val (older, _) = aRecordDeviceBChangedLast(recordId)
        val highest = api.readJson(api.pull(deviceA))["next_cursor"]["value"].asString()

        val result = api.purgeRecord(deviceA, recordId, older)

        assertThat(result.response.status).isEqualTo(HttpStatus.CONFLICT.value())
        assertThat(api.readJson(result)["error"].asString())
            .isEqualTo("record_changed")
        val rows = pulledSnapshots(deviceB, "0").values()
            .filter { it["record_id"].asString() == recordId }
        assertThat(rows.map { it["content_json"].asString() })
            .containsExactly("trashed", "restored")
        // Nothing announced and no sequence spent.
        assertThat(pulledSnapshots(deviceB, highest)).isEmpty()
        val next = api.readJson(api.push(deviceA, pushBody(UUID.randomUUID().toString())))
        assertThat(next["first_seq"].asLong()).isEqualTo(highest.toLong() + 1)
    }

    @Test
    fun `a sibling's push between the deleter's pull and its delete is what refuses it`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "trashed")
        val pulled = api.readJson(api.pull(deviceA))
        val applied = pulled["snapshots"].values()
            .filter { it["record_id"].asString() == recordId }
            .maxOf { it["seq"].asLong() }
        val restored = push(deviceB, recordId, "restored")["last_seq"].asLong()

        val refused = api.purgeRecord(deviceA, recordId, applied)
        val afterPulling = api.purgeRecord(deviceA, recordId, restored)

        assertThat(refused.response.status).isEqualTo(HttpStatus.CONFLICT.value())
        assertThat(afterPulling.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(api.readJson(afterPulling)["purged_count"].asInt()).isEqualTo(2)
    }

    @Test
    fun `a delete naming the newest live row drops every row and tombstones`() {
        val recordId = UUID.randomUUID().toString()
        val (_, newer) = aRecordDeviceBChangedLast(recordId)

        val result = api.purgeRecord(deviceA, recordId, newer)

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(api.readJson(result)["purged_count"].asInt()).isEqualTo(2)
        val rows = pulledSnapshots(deviceB, "0").values()
            .filter { it["record_id"].asString() == recordId }
        assertThat(rows.map { it["deleted"].asBoolean() }).containsExactly(true)
    }

    @Test
    fun `a delete without an applied seq is refused as invalid`() {
        val recordId = UUID.randomUUID().toString()
        push(deviceA, recordId, "kept")

        val missing = api.purgeRecordNaming(deviceA, recordId, null)
        val negative = api.purgeRecordNaming(deviceA, recordId, "-1")
        val notANumber = api.purgeRecordNaming(deviceA, recordId, "forty")

        for (result in listOf(missing, negative, notANumber)) {
            assertThat(result.response.status)
                .isEqualTo(HttpStatus.BAD_REQUEST.value())
            assertThat(api.readJson(result)["error"].asString())
                .isEqualTo("applied_seq_invalid")
        }
        assertThat(pulledSnapshots(deviceB, "0")).hasSize(1)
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
