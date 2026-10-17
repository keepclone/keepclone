package com.keepclone.backend.sync

import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.NamedLog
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
import org.springframework.test.web.servlet.MvcResult
import tools.jackson.databind.ObjectMapper
import java.util.UUID
import java.util.concurrent.atomic.AtomicReference

/**
 * A server restored from an older backup, and the devices that read the
 * log before it (`doc/adr/0045-a-restored-log-is-found-by-its-identity.md`).
 *
 * The restore is made in SQL, as a backup taken when the log ended at
 * [RESTORED_END] would leave the account: the rows above it gone,
 * `last_seq` back at it, a device's cursor no further, and the log's
 * identity as it was then -- the same one the devices hold. Each test
 * then drives the API as a device that read three rows before the
 * restore.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class, RestoredLogApiTest.SeamedSnapshots::class)
class RestoredLogApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val jdbc: JdbcClient,
    private val snapshots: LockSeamedSnapshots,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var accountId: UUID
    private lateinit var phone: String
    private lateinit var tablet: String
    private lateinit var keptRecord: String
    private lateinit var oldLog: String

    /** What the phone and the tablet name after reading rows 1 to 3. */
    private val beforeTheRestore get() = NamedLog(oldLog, seen = 3)

    @BeforeEach
    fun setUp() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val enrolled = api.readJson(api.enrolResult(apiKey, "phone"))
        accountId = UUID.fromString(enrolled["account_id"].asString())
        phone = enrolled["token"].asString()
        tablet = api.enrol(apiKey, "tablet")
        keptRecord = UUID.randomUUID().toString()
        push(phone, delta(keptRecord))
        push(phone, delta(UUID.randomUUID().toString()))
        push(phone, delta(UUID.randomUUID().toString()))
        val pulled = api.readJson(api.pull(tablet))
        assertThat(pulled["next_cursor"]["value"].asString()).isEqualTo("3")
        oldLog = pulled["log_id"].asString()
        restoreTo(RESTORED_END)
    }

    @Test
    fun `a pull from beyond the restored end is refused with a new log`() {
        val refused = api.pull(tablet, "3", beforeTheRestore)

        assertThat(refused.response.status).isEqualTo(409)
        assertThat(errorOf(refused)).isEqualTo("log_restarted")
        val newLog = logIdOf(refused)
        assertThat(newLog).isNotEqualTo(oldLog)
        assertThat(cursorOf("tablet")).isEqualTo(RESTORED_END)
        val reread = api.readJson(api.pull(tablet, "0", NamedLog(newLog, 0)))
        assertThat(reread["log_id"].asString()).isEqualTo(newLog)
        assertThat(reread["snapshots"]).hasSize(1)
    }

    @Test
    fun `a device below the restored end is told by what it heard`() {
        // Its cursor is inside the log; only Seen says it heard row 3.
        val refused = api.pull(tablet, "0", beforeTheRestore)

        assertThat(refused.response.status).isEqualTo(409)
        assertThat(logIdOf(refused)).isNotEqualTo(oldLog)
    }

    @Test
    fun `a call naming the old log is refused once the log has grown past it`() {
        val newLog = logIdOf(api.pull(phone, "3", beforeTheRestore))
        repeat(5) {
            push(phone, delta(UUID.randomUUID().toString()), NamedLog(newLog, 1))
        }

        // The log ends at 6 now, above every position the tablet names: only
        // the identity says it read another log. A new identity rolled back
        // with the refusal that announced it would let every call here in.
        val refusals = listOf(
            api.pull(tablet, "3", beforeTheRestore),
            api.push(tablet, delta(UUID.randomUUID().toString()), beforeTheRestore),
            api.purgeRecord(tablet, keptRecord, 3, beforeTheRestore),
            api.fetchRecords(tablet, listOf(keptRecord), beforeTheRestore),
            api.purgeSnapshots(tablet, listOf(1), beforeTheRestore),
        )

        assertThat(refusals.map { it.response.status }).containsOnly(409)
        assertThat(refusals.map(::logIdOf)).containsOnly(newLog)
        assertThat(lastSeq()).isEqualTo(6)
    }

    @Test
    fun `a refused push stores nothing, spends no sequence and compacts nothing`() {
        val ahead = """{"snapshots": [
            ${row(keptRecord, "checkpoint", pulledThroughSeq = 3)},
            ${row(UUID.randomUUID().toString(), "delta")}]}"""

        val refused = api.push(tablet, ahead)

        assertThat(refused.response.status).isEqualTo(409)
        assertThat(lastSeq()).isEqualTo(RESTORED_END)
        assertThat(storedSeqs()).containsExactly(1L)
    }

    @Test
    fun `a refused delete drops nothing and leaves no tombstone`() {
        val refused = api.purgeRecord(tablet, keptRecord, 3, beforeTheRestore)

        assertThat(refused.response.status).isEqualTo(409)
        assertThat(errorOf(refused)).isEqualTo("log_restarted")
        assertThat(lastSeq()).isEqualTo(RESTORED_END)
        assertThat(storedSeqs()).containsExactly(1L)
    }

    @Test
    fun `calls without the headers, or inside the current log, go on as before`() {
        val plain = api.pull(tablet)
        val current = NamedLog(oldLog, seen = RESTORED_END)
        val named = api.pull(tablet, "1", current)
        val pushed = api.push(phone, delta(UUID.randomUUID().toString()), current)
        val deleted = api.purgeRecord(phone, keptRecord, 1, current)

        assertThat(listOf(plain, named, pushed, deleted).map { it.response.status })
            .containsOnly(200)
        assertThat(api.readJson(plain)["log_id"].asString()).isEqualTo(oldLog)
        assertThat(api.readJson(named)["log_id"].asString()).isEqualTo(oldLog)
        assertThat(lastSeq()).isEqualTo(RESTORED_END + 2)
    }

    @Test
    fun `a seen position below zero is refused as invalid`() {
        val result = api.pull(tablet, "0", NamedLog(oldLog, seen = -1))

        assertThat(result.response.status).isEqualTo(400)
        assertThat(errorOf(result)).isEqualTo("log_seen_invalid")
    }

    @Test
    fun `two devices finding the same restore at once are given one new log`() {
        // The tablet's call runs to its end while the phone's waits for the
        // account lock, holding the old identity it read before: the phone's
        // must find the new one under the lock, not replace it again.
        val tablets = AtomicReference<MvcResult>()
        snapshots.onceBeforeTheLock {
            val call = Thread {
                tablets.set(api.pull(tablet, "3", beforeTheRestore))
            }
            call.start()
            call.join()
        }

        val phones = api.pull(phone, "3", beforeTheRestore)

        assertThat(listOf(phones, tablets.get()).map { it.response.status })
            .containsOnly(409)
        assertThat(logIdOf(phones)).isEqualTo(logIdOf(tablets.get()))
        assertThat(logIdOf(phones)).isNotEqualTo(oldLog)
    }

    @Test
    fun `a backup from before the log had an identity is told by the identity`() {
        jdbc.sql("delete from sync_log_identities where account_id = :accountId")
            .param("accountId", accountId)
            .update()

        val refused = api.pull(tablet, "1", NamedLog(oldLog, seen = 1))

        assertThat(refused.response.status).isEqualTo(409)
        assertThat(logIdOf(refused)).isNotEqualTo(oldLog)
    }

    /** The account as a backup taken when its log ended at [end] holds it. */
    private fun restoreTo(end: Long) {
        jdbc.sql("delete from sync_snapshots where account_id = :accountId and seq > :end")
            .param("accountId", accountId)
            .param("end", end)
            .update()
        jdbc.sql("update accounts set last_seq = :end where id = :accountId")
            .param("accountId", accountId)
            .param("end", end)
            .update()
        jdbc.sql(
            """
            update sync_device_cursors set last_pulled_seq = least(last_pulled_seq, :end)
            where account_id = :accountId
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("end", end)
            .update()
    }

    private fun push(token: String, body: String, log: NamedLog = NamedLog()) {
        val result = api.push(token, body, log)
        assertThat(result.response.status).isEqualTo(200)
        assertThat(api.readJson(result)["rejected"]).isEmpty()
    }

    private fun delta(recordId: String) =
        """{"snapshots": [${row(recordId, "delta")}]}"""

    private fun row(
        recordId: String,
        kind: String,
        pulledThroughSeq: Long? = null,
    ): String {
        val position = pulledThroughSeq
            ?.let { """, "pulled_through_seq": $it""" }
            ?: ""
        return """{"client_change_id": "${UUID.randomUUID()}",
            "record_id": "$recordId", "content_json": "x",
            "kind": "$kind"$position}"""
    }

    private fun errorOf(result: MvcResult) =
        api.readJson(result)["error"].asString()

    private fun logIdOf(result: MvcResult) =
        api.readJson(result)["log_id"].asString()

    private fun lastSeq(): Long =
        jdbc.sql("select last_seq from accounts where id = :accountId")
            .param("accountId", accountId)
            .query(Long::class.java)
            .single()

    private fun storedSeqs(): List<Long> =
        jdbc.sql(
            "select seq from sync_snapshots where account_id = :accountId order by seq",
        )
            .param("accountId", accountId)
            .query { rs, _ -> rs.getLong("seq") }
            .list()

    /** Where sync last wrote the named device's pull position. */
    private fun cursorOf(deviceName: String): Long =
        jdbc.sql(
            """
            select c.last_pulled_seq from sync_device_cursors c
            join auth_devices d on d.id = c.device_id
            where d.account_id = :accountId and d.device_id = :deviceName
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("deviceName", deviceName)
            .query(Long::class.java)
            .single()

    private companion object {
        /** Where the restored log ends: the backup held row 1 of 3. */
        const val RESTORED_END = 1L
    }

    @TestConfiguration(proxyBeanMethods = false)
    class SeamedSnapshots {

        /**
         * Takes precedence over the scanned repository, so the check runs
         * through the seam without the production code knowing one exists.
         */
        @Bean
        @Primary
        fun lockSeamedSnapshots(jdbc: JdbcClient) = LockSeamedSnapshots(jdbc)
    }

    /**
     * A repository that lets a test run another call to its end just
     * before the next one takes the account lock: two calls with the same
     * evidence, the second waiting on the lock the first holds.
     */
    class LockSeamedSnapshots(jdbc: JdbcClient) : SnapshotsRepository(jdbc) {

        private val pending = AtomicReference<(() -> Unit)?>(null)

        /** Runs [action] once, right before the next account lock. */
        fun onceBeforeTheLock(action: () -> Unit) = pending.set(action)

        override fun lockAccount(accountId: UUID) {
            pending.getAndSet(null)?.invoke()
            super.lockAccount(accountId)
        }
    }
}
