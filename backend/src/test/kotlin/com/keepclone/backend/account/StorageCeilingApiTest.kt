package com.keepclone.backend.account

import com.keepclone.backend.attachment.BlobInsert
import com.keepclone.backend.attachment.BlobsRepository
import com.keepclone.backend.support.APPLIED_EVERY_ROW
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
import java.time.Instant
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * An account held to a storage limit, over the wire, on a deployment that
 * sets no default -- so every limit here is one the test wrote onto the
 * account row itself, the way an operator would.
 *
 * Every limit is arithmetic on payloads of a known size, and the interesting
 * ones sit exactly at the figure and one byte below it: a comparison that is
 * off by one passes every test that leaves room to spare.
 *
 * The payloads are ASCII, so their length is their byte count -- which is
 * the shape of a real envelope too (`doc/encryption.md`).
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class, StorageCeilingApiTest.SeamedBlobs::class)
class StorageCeilingApiTest @Autowired constructor(
    mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
    private val jdbc: JdbcClient,
    private val blobs: InterleavingUploads,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var accountId: UUID
    private lateinit var deviceA: String
    private lateinit var deviceB: String

    @BeforeEach
    fun setUp() {
        val created = api.readJson(api.createAccount())
        accountId = UUID.fromString(created["account_id"].asString())
        deviceA = api.enrol(created["api_key"].asString(), "device-a")
        deviceB = api.enrol(created["api_key"].asString(), "device-b")
    }

    @Test
    fun `a push that brings the account exactly to its limit is stored`() {
        limitTo(20)
        val recordId = newRecordId()
        val first = UUID.randomUUID()
        val second = UUID.randomUUID()

        val ack = pushed(
            snapshot(recordId, first, payload(10)),
            snapshot(recordId, second, payload(10)),
        )

        assertThat(ack["rejected"]).isEmpty()
        assertThat(storedChangeIds(ack))
            .containsExactlyInAnyOrder(first, second)
        assertThat(totalBytes()).isEqualTo(20)
    }

    @Test
    fun `a push one byte past the limit is refused whole and reaches no sibling`() {
        limitTo(19)
        val recordId = newRecordId()
        val first = UUID.randomUUID()
        val second = UUID.randomUUID()

        val result = api.push(
            deviceA,
            batch(
                snapshot(recordId, first, payload(10)),
                snapshot(recordId, second, payload(10)),
            ),
        )

        // A 200: a refusal is per record, and a client that deleted its
        // outbox on the status alone would lose exactly these rows.
        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        val ack = api.readJson(result)
        assertThat(refusals(ack)).containsExactlyInAnyOrder(
            first to "account_full",
            second to "account_full",
        )
        assertThat(ack["rejected"].values().none { it.has("field") }).isTrue()
        assertThat(ack["seq_by_client_change_id"]).isEmpty()
        assertThat(api.readJson(api.pull(deviceB))["snapshots"]).isEmpty()
        assertThat(totalBytes()).isZero()
    }

    @Test
    fun `a group that does not fit is refused while a smaller one behind it is stored`() {
        limitTo(10)
        val fits = UUID.randomUUID()
        val tooLarge = UUID.randomUUID()
        val fitsAfter = UUID.randomUUID()

        val ack = pushed(
            snapshot(newRecordId(), fits, payload(4)),
            snapshot(newRecordId(), tooLarge, payload(8)),
            snapshot(newRecordId(), fitsAfter, payload(5)),
        )

        assertThat(storedChangeIds(ack))
            .containsExactlyInAnyOrder(fits, fitsAfter)
        assertThat(refusals(ack)).containsExactly(tooLarge to "account_full")
        // The refused group took no sequence, so the two stored ones still
        // occupy one contiguous range.
        assertThat(ack["last_seq"].asLong() - ack["first_seq"].asLong())
            .isEqualTo(1)
        assertThat(totalBytes()).isEqualTo(9)
    }

    @Test
    fun `a replayed push is acknowledged with the same sequences however full the account is`() {
        val body = batch(snapshotOf(payload(10)))
        val original = api.readJson(api.push(deviceA, body))
        limitTo(0)

        val replay = api.readJson(api.push(deviceA, body))

        assertThat(replay["rejected"]).isEmpty()
        assertThat(replay["seq_by_client_change_id"])
            .isEqualTo(original["seq_by_client_change_id"])
        assertThat(replay.has("first_seq")).isFalse()
    }

    @Test
    fun `a partly stored batch is charged only for what it has not stored yet`() {
        val recordId = newRecordId()
        val stored = snapshot(recordId, UUID.randomUUID(), payload(10))
        pushed(stored)
        limitTo(15)
        val newer = UUID.randomUUID()

        // The ack for the first push was lost, and the retry carries one
        // more version. Counting the stored one again would need 25 bytes of
        // room for a write that adds 5.
        val ack = pushed(stored, snapshot(recordId, newer, payload(5)))

        assertThat(ack["rejected"]).isEmpty()
        assertThat(storedChangeIds(ack)).contains(newer)
        assertThat(totalBytes()).isEqualTo(15)
    }

    @Test
    fun `a record the account deleted is refused as deleted however full the account is`() {
        val recordId = newRecordId()
        pushed(snapshot(recordId, UUID.randomUUID(), payload(10)))
        api.purgeRecord(deviceA, recordId, APPLIED_EVERY_ROW)
        limitTo(0)
        val edit = UUID.randomUUID()

        val ack = pushed(snapshot(recordId, edit, payload(10)))

        // Told `account_full`, the device would wait for room that storing
        // the edit would never make right; told the record is deleted, it
        // pulls the tombstone and keeps the edit as a note of its own.
        assertThat(refusals(ack)).containsExactly(edit to "record_deleted")
    }

    @Test
    fun `an upload that brings the account exactly to its limit is stored`() {
        limitTo(16)
        val bytes = blob(16)

        val result = api.uploadBlob(deviceA, sha256(bytes), bytes)

        assertThat(result.response.status).isEqualTo(HttpStatus.CREATED.value())
        assertThat(totalBytes()).isEqualTo(16)
    }

    @Test
    fun `an upload one byte past the limit answers 507 and stores nothing`() {
        limitTo(15)
        val bytes = blob(16)

        val result = api.uploadBlob(deviceA, sha256(bytes), bytes)

        assertThat(result.response.status)
            .isEqualTo(HttpStatus.INSUFFICIENT_STORAGE.value())
        assertThat(api.readJson(result)["error"].asString())
            .isEqualTo("account_full")
        assertThat(totalBytes()).isZero()
        assertThat(api.downloadBlob(deviceA, sha256(bytes)).response.status)
            .isEqualTo(HttpStatus.NOT_FOUND.value())
    }

    @Test
    fun `re-uploading a blob the account already holds is answered however full the account is`() {
        val bytes = blob(16)
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        limitTo(0)

        // The replay adds nothing. Refusing it would hold back a device
        // whose ack was lost for bytes that are already stored.
        val result = api.uploadBlob(deviceA, sha256(bytes), bytes)

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `two uploads racing for the last of the room store one and refuse the other`() {
        limitTo(16)
        val first = blob(16, marker = 'a')
        val second = blob(16, marker = 'b')
        val racing = uploadDuringNextStore(second)

        val stored = api.uploadBlob(deviceA, sha256(first), first)

        // The assertion the row lock exists for. Each upload reads the figure
        // without the other's uncommitted row, so without the lock the second
        // would find the same room the first did and both would be stored.
        assertThat(stored.response.status).isEqualTo(HttpStatus.CREATED.value())
        assertThat(racing.finishedDuringFirst).isFalse()
        assertThat(racing.status)
            .isEqualTo(HttpStatus.INSUFFICIENT_STORAGE.value())
        assertThat(totalBytes()).isEqualTo(16)
    }

    @Test
    fun `an account at its limit can still purge, delete and rewrap, and then write again`() {
        api.createKeyMaterial(deviceA, """{"wrapped":"keyring"}""")
        val recordId = newRecordId()
        val older = seqOf(pushed(snapshotOf(payload(10), recordId)))
        pushed(snapshotOf(payload(10), recordId))
        val bytes = blob(16)
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        limitTo(totalBytes())
        assertThat(refusals(pushed(oneMoreByte()))).hasSize(1)

        val rewrapped =
            api.replaceKeyMaterial(deviceA, """{"wrapped":"again"}""")
        val versionsPurged =
            api.readJson(api.purgeSnapshots(deviceA, listOf(older)))
        val recordPurged =
            api.readJson(api.purgeRecord(deviceA, recordId, APPLIED_EVERY_ROW))
        val deleted = api.deleteBlob(deviceA, sha256(bytes))

        assertThat(rewrapped.response.status)
            .isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(versionsPurged["purged_count"].asInt()).isEqualTo(1)
        assertThat(recordPurged["purged_count"].asInt()).isEqualTo(1)
        assertThat(deleted.response.status)
            .isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(pushed(oneMoreByte())["rejected"]).isEmpty()
    }

    @Test
    fun `deleting a blob on a full account gives its room back`() {
        val bytes = blob(16)
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        limitTo(16)
        val next = blob(16, marker = 'n')
        assertThat(api.uploadBlob(deviceA, sha256(next), next).response.status)
            .isEqualTo(HttpStatus.INSUFFICIENT_STORAGE.value())

        val deleted = api.deleteBlob(deviceA, sha256(bytes))

        assertThat(deleted.response.status)
            .isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(totalBytes()).isZero()
        assertThat(api.uploadBlob(deviceA, sha256(next), next).response.status)
            .isEqualTo(HttpStatus.CREATED.value())
    }

    @Test
    fun `an account whose own limit has lapsed is unbounded when the deployment sets no default`() {
        limitTo(0, lapsingIn = Duration.ofDays(-1))

        val ack = pushed(snapshotOf(payload(10)))

        assertThat(ack["rejected"]).isEmpty()
        val storage = storage()
        assertThat(storage.has("limit_bytes")).isFalse()
        assertThat(storage.has("limit_until")).isFalse()
    }

    @Test
    fun `an account told its limit is told when it lapses`() {
        limitTo(1000, lapsingIn = Duration.ofDays(30))

        val storage = storage()

        assertThat(storage["limit_bytes"].asLong()).isEqualTo(1000)
        // An ISO-8601 instant, the shape every other timestamp on this API
        // takes -- read as the string it is on the wire.
        assertThat(Instant.parse(storage["limit_until"].asString()))
            .isAfter(Instant.now())
    }

    @Test
    fun `a limit that does not lapse is told without an end`() {
        limitTo(1000)

        val storage = storage()

        assertThat(storage["limit_bytes"].asLong()).isEqualTo(1000)
        assertThat(storage.has("limit_until")).isFalse()
    }

    @Test
    fun `an account nothing bounds is told of no limit`() {
        val storage = storage()

        assertThat(storage.has("limit_bytes")).isFalse()
        assertThat(storage.has("limit_until")).isFalse()
    }

    /**
     * Writes a limit onto the account row, as an operator would by hand --
     * nothing in the application sets one
     * (`doc/adr/0035-an-accounts-storage-is-bounded.md`).
     *
     * The expiry is computed by Postgres from an offset, so no timestamp is
     * bound from here and the trap about pgjdbc and `Instant` does not
     * apply.
     */
    @Test
    fun `a full account accepts a checkpoint that frees more than it adds`() {
        val recordId = newRecordId()
        pushed(snapshotOf(payload(10), recordId))
        val position = pushed(snapshotOf(payload(10), recordId))["last_seq"]
        limitTo(20)

        val ack = pushed(checkpoint(recordId, payload(15), position.asLong()))

        // Refusing it would leave a full account without the one write that
        // shrinks it (ADR-0035 §4).
        assertThat(ack["rejected"]).isEmpty()
        assertThat(totalBytes()).isEqualTo(15)
    }

    @Test
    fun `a full account accepts a checkpoint that cuts its record's history`() {
        val recordId = newRecordId()
        val first = pushed(checkpoint(recordId, payload(10), 0))
        val second = pushed(checkpoint(recordId, payload(10), seqOf(first)))
        limitTo(20)

        val ack = pushed(
            checkpoint(recordId, payload(15), seqOf(second), cutsHistory = true),
        )

        // The two it replaces are 20 bytes the cut frees, so the charge is
        // negative and the account has room for a write 5 bytes larger than
        // what it already refuses (ADR-0035 §4). The figure falling to the
        // cut's own size is what says the older checkpoints are gone.
        assertThat(ack["rejected"]).isEmpty()
        assertThat(totalBytes()).isEqualTo(15)
    }

    @Test
    fun `a full account refuses a checkpoint that frees less than it adds`() {
        val recordId = newRecordId()
        pushed(snapshotOf(payload(16)))
        val position = pushed(snapshotOf(payload(4), recordId))["last_seq"]
        limitTo(20)
        val grows = checkpoint(recordId, payload(10), position.asLong())

        val ack = pushed(grows)

        assertThat(refusals(ack).map { it.second })
            .containsExactly("account_full")
        // Measuring it stored nothing and deleted nothing: the delta it
        // holds is still there.
        assertThat(totalBytes()).isEqualTo(20)
        assertThat(api.readJson(api.pull(deviceB))["snapshots"]).hasSize(2)
    }

    @Test
    fun `a delta to a full account is still refused`() {
        val recordId = newRecordId()
        pushed(snapshotOf(payload(20), recordId))
        limitTo(20)

        val ack = pushed(snapshotOf(payload(1), recordId))

        assertThat(refusals(ack).map { it.second })
            .containsExactly("account_full")
        assertThat(totalBytes()).isEqualTo(20)
    }

    private fun limitTo(bytes: Long, lapsingIn: Duration? = null) {
        val until = if (lapsingIn == null) {
            "null"
        } else {
            "now() + make_interval(secs => ${lapsingIn.toSeconds()})"
        }
        jdbc.sql(
            """
            update accounts
            set storage_limit_bytes = :bytes, storage_limit_until = $until
            where id = :accountId
            """.trimIndent(),
        )
            .param("bytes", bytes)
            .param("accountId", accountId)
            .update()
    }

    private fun storage(): JsonNode = api.readJson(api.accountStorage(deviceA))

    private fun totalBytes(): Long = storage()["total_bytes"].asLong()

    private fun newRecordId() = UUID.randomUUID().toString()

    private fun payload(length: Int) = "x".repeat(length)

    private fun oneMoreByte() = snapshotOf(payload(1))

    /** One version of [recordId] under a fresh change id. */
    private fun snapshotOf(
        contentJson: String,
        recordId: String = newRecordId(),
    ) = snapshot(recordId, UUID.randomUUID(), contentJson)

    private fun snapshot(
        recordId: String,
        clientChangeId: UUID,
        contentJson: String,
    ): Map<String, Any> = mapOf(
        "client_change_id" to clientChangeId.toString(),
        "record_id" to recordId,
        "content_json" to contentJson,
        "kind" to "delta",
    )

    /**
     * A checkpoint of [recordId] whose writer had pulled [position], and
     * which with [cutsHistory] leaves its record no older checkpoint.
     */
    private fun checkpoint(
        recordId: String,
        contentJson: String,
        position: Long,
        cutsHistory: Boolean = false,
    ): Map<String, Any> =
        snapshot(recordId, UUID.randomUUID(), contentJson) + mapOf(
            "kind" to "checkpoint",
            "pulled_through_seq" to position,
            "cuts_history" to cutsHistory,
        )

    private fun batch(vararg snapshots: Map<String, Any>): String =
        objectMapper.writeValueAsString(
            mapOf("snapshots" to snapshots.toList()),
        )

    private fun pushed(vararg snapshots: Map<String, Any>): JsonNode =
        api.readJson(api.push(deviceA, batch(*snapshots)))

    private fun storedChangeIds(ack: JsonNode): List<UUID> =
        ack["seq_by_client_change_id"].propertyNames().map(UUID::fromString)

    private fun seqOf(ack: JsonNode): Long =
        ack["seq_by_client_change_id"].values().single().asLong()

    private fun refusals(ack: JsonNode): List<Pair<UUID, String>> =
        ack["rejected"].values().map {
            UUID.fromString(it["client_change_id"].asString()) to
                it["reason"].asString()
        }

    /** Stand-in for a sealed attachment of an exact size. */
    private fun blob(size: Int, marker: Char = 'b') =
        ByteArray(size) { marker.code.toByte() }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString(separator = "") { "%02x".format(it) }

    /**
     * Arranges for [bytes] to be uploaded by device B in the middle of the
     * next upload's store, after it has been told it fits and before its row
     * is written.
     *
     * On a thread of its own and *awaited with a timeout* rather than
     * joined: under the lock it cannot finish until the first upload
     * commits, so joining here would wait for a transaction that is waiting
     * for this.
     */
    private fun uploadDuringNextStore(bytes: ByteArray): RacingUpload {
        val upload = RacingUpload()
        blobs.onceBeforeInsert {
            upload.start { api.uploadBlob(deviceB, sha256(bytes), bytes) }
        }
        return upload
    }

    /** An upload scheduled into another one, and whether it got in first. */
    private class RacingUpload {

        private val finished = CountDownLatch(1)
        private val result = AtomicReference<Result<MvcResult>>()
        private var thread: Thread? = null
        var finishedDuringFirst: Boolean = false
            private set

        fun start(call: () -> MvcResult) {
            thread = Thread {
                result.set(runCatching(call))
                finished.countDown()
            }.also(Thread::start)
            finishedDuringFirst = finished.await(1, TimeUnit.SECONDS)
        }

        val status: Int
            get() {
                checkNotNull(thread) { "the first upload never stored" }.join()
                return result.get().getOrThrow().response.status
            }
    }

    @TestConfiguration(proxyBeanMethods = false)
    class SeamedBlobs {

        /**
         * Takes precedence over the scanned repository, so an upload runs
         * through the seam without the production code knowing one exists.
         */
        @Bean
        @Primary
        fun interleavingUploads(jdbc: JdbcClient) = InterleavingUploads(jdbc)
    }

    /**
     * A repository that lets a test start an upload inside another one.
     *
     * The action runs immediately before the write, which for a new blob is
     * after the ceiling has read the figure and taken the account row --
     * exactly the gap an unlocked check would leave open.
     */
    class InterleavingUploads(jdbc: JdbcClient) : BlobsRepository(jdbc) {

        private val pending = AtomicReference<(() -> Unit)?>(null)

        /** Runs [action] once, just before the next insert. */
        fun onceBeforeInsert(action: () -> Unit) = pending.set(action)

        override fun insert(
            accountId: UUID,
            ciphertextHash: String,
            bytes: ByteArray,
        ): BlobInsert {
            pending.getAndSet(null)?.invoke()
            return super.insert(accountId, ciphertextHash, bytes)
        }
    }
}
