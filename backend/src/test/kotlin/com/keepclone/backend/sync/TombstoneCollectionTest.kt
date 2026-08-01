package com.keepclone.backend.sync

import com.keepclone.backend.device.DeviceRepository
import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.ObjectMapper
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID

/**
 * A tombstone exists only to tell siblings a note is gone, so it may be
 * dropped once they have all heard. These cover the two halves of making
 * that terminate: waiting for every device, and eventually giving up on one.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class TombstoneCollectionTest(
    @Autowired mockMvc: MockMvc,
    @Autowired objectMapper: ObjectMapper,
    @Autowired private val syncService: SyncService,
    @Autowired private val devices: DeviceRepository,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private val password = "correct horse battery"

    private lateinit var accountId: UUID
    private lateinit var deviceA: String
    private lateinit var deviceB: String

    // Device ids must be unique per test: the schema scopes them per account,
    // but these tests look rows up across the whole table.
    private lateinit var deviceAId: String
    private lateinit var deviceBId: String

    @BeforeEach
    fun setUp() {
        val run = System.nanoTime()
        val email = "user-$run@example.test"
        deviceAId = "device-a-$run"
        deviceBId = "device-b-$run"
        api.register(email, password)
        deviceA = api.login(email, password, deviceAId)
        deviceB = api.login(email, password, deviceBId)
        accountId = deviceRow(deviceAId).accountId
    }

    private fun deviceRow(deviceId: String) =
        devices.findAll().first { it.deviceId == deviceId }

    private fun purgedNote(): String {
        val recordId = UUID.randomUUID().toString()
        api.push(
            deviceA,
            """{"snapshots":[{"client_change_id":"${UUID.randomUUID()}",
               "record_id":"$recordId","content_json":"{}"}]}""",
        )
        api.purgeRecord(deviceA, recordId)
        return recordId
    }

    private fun tombstonesVisibleTo(token: String): Int =
        api.readJson(api.pull(token))["snapshots"].count { it["deleted"].asBoolean() }

    @Test
    fun `a tombstone survives until every device has pulled it`() {
        purgedNote()
        api.pull(deviceA)

        val collected = syncService.collectTombstones(accountId)

        // B has not pulled, so its cursor still sits behind the tombstone.
        assertThat(collected).isEqualTo(0)
        assertThat(tombstonesVisibleTo(deviceB)).isEqualTo(1)
    }

    @Test
    fun `a tombstone is collected once every device has pulled it`() {
        purgedNote()
        api.pull(deviceA)
        api.pull(deviceB)

        val collected = syncService.collectTombstones(accountId)

        assertThat(collected).isEqualTo(1)
    }

    @Test
    fun `an inactive device stops holding tombstones back`() {
        purgedNote()
        api.pull(deviceA)
        val stale = deviceRow(deviceBId)
        stale.lastSeenAt = Instant.now().minus(365, ChronoUnit.DAYS)
        devices.save(stale)

        syncService.signOutInactiveDevices()
        val collected = syncService.collectTombstones(accountId)

        // Without the sign-out, a phone left in a drawer would pin every
        // tombstone on the account forever.
        assertThat(collected).isEqualTo(1)
        assertThat(devices.findAll().none { it.deviceId == deviceBId }).isTrue()
    }

    @Test
    fun `a signed-out device is no longer authorized`() {
        val stale = deviceRow(deviceBId)
        stale.lastSeenAt = Instant.now().minus(365, ChronoUnit.DAYS)
        devices.save(stale)

        syncService.signOutInactiveDevices()

        val result = api.pull(deviceB)
        assertThat(result.response.status).isEqualTo(401)
    }
}
