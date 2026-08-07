package com.keepclone.backend.sync

import com.keepclone.backend.auth.DeviceRepository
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
import tools.jackson.databind.ObjectMapper
import java.util.UUID

/**
 * Sync's cursor table against the devices auth actually holds.
 *
 * Auth publishes nothing when a device appears or goes away, so everything
 * here is sync noticing on its own
 * (`doc/adr/0025-backend-slices-own-their-tables.md`). The cursor rows are
 * read straight out of Postgres because there is no HTTP surface for them and
 * inventing one to make a test comfortable would be the wrong trade.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class DeviceCursorReconciliationTest(
    @Autowired mockMvc: MockMvc,
    @Autowired objectMapper: ObjectMapper,
    @Autowired private val reconciler: DeviceCursorReconciler,
    @Autowired private val devices: DeviceRepository,
    @Autowired private val jdbc: JdbcClient,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    private lateinit var deviceAId: String
    private lateinit var deviceBId: String
    private lateinit var deviceA: String
    private lateinit var deviceB: String

    @BeforeEach
    fun setUp() {
        val run = System.nanoTime()
        deviceAId = "cursor-a-$run"
        deviceBId = "cursor-b-$run"
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        deviceA = api.enrol(apiKey, deviceAId)
        deviceB = api.enrol(apiKey, deviceBId)
    }

    private fun rowIdOf(deviceId: String): UUID =
        devices.findAll().first { it.deviceId == deviceId }.id

    private fun cursorOf(deviceId: String): Long? = jdbc.sql(
        "select last_pulled_seq from sync_device_cursors where device_id = :deviceId",
    )
        .param("deviceId", rowIdOf(deviceId))
        .query(Long::class.java)
        .optional()
        .orElse(null)

    private fun hasCursorRow(deviceRowId: UUID): Boolean = jdbc.sql(
        "select 1 from sync_device_cursors where device_id = :deviceId",
    )
        .param("deviceId", deviceRowId)
        .query(Int::class.java)
        .optional()
        .isPresent

    @Test
    fun `enrolling alone creates no cursor`() {
        assertThat(cursorOf(deviceAId)).isNull()
    }

    @Test
    fun `a first pull creates the cursor even though the page comes back empty`() {
        // The branch an implementation is most likely to skip, and the one
        // every ordinary device takes: nothing to deliver, so nothing obvious
        // to write -- except the row that makes this device count.
        val pulled = api.readJson(api.pull(deviceA))

        assertThat(pulled["snapshots"]).isEmpty()
        assertThat(cursorOf(deviceAId)).isNotNull()
    }

    @Test
    fun `a device that enrolled and never pulled is seeded by the pass`() {
        api.pull(deviceA)

        reconciler.seedMissingCursors()

        assertThat(cursorOf(deviceBId)).isEqualTo(0)
    }

    @Test
    fun `seeding twice creates nothing the second time`() {
        reconciler.seedMissingCursors()
        api.pull(deviceA)
        val afterPull = cursorOf(deviceAId)

        reconciler.seedMissingCursors()

        // Seeding must never walk a real cursor back to zero, which is the
        // failure an "insert or replace" would produce and this would not.
        assertThat(cursorOf(deviceAId)).isEqualTo(afterPull)
    }

    @Test
    fun `a revoked device's cursor is forgotten`() {
        api.pull(deviceA)
        api.pull(deviceB)
        val revoked = rowIdOf(deviceBId)
        api.revokeDevice(deviceA, revoked.toString())

        reconciler.forgetRevokedDevices()

        assertThat(hasCursorRow(revoked)).isFalse()
        assertThat(cursorOf(deviceAId)).isNotNull()
    }

    @Test
    fun `a pull never moves a cursor backwards`() {
        api.push(
            deviceA,
            """{"snapshots":[{"client_change_id":"${UUID.randomUUID()}",
               "record_id":"${UUID.randomUUID()}","content_json":"{}"}]}""",
        )
        val ahead = api.readJson(api.pull(deviceA))["next_cursor"]["value"].asString()

        api.pull(deviceA, "0")

        // A client replaying an old cursor must not be able to rewind what
        // the server believes it has delivered, or a tombstone it already
        // acknowledged would be pinned again.
        assertThat(cursorOf(deviceAId)).isEqualTo(ahead.toLong())
    }
}
