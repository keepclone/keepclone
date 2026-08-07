package com.keepclone.backend.sync

import com.keepclone.backend.auth.DeviceRepository
import com.keepclone.backend.auth.InactiveDeviceSignOut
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
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID

/**
 * A tombstone exists only to tell siblings a note is gone, so it may be
 * dropped once they have all heard. These cover the two halves of making that
 * terminate: waiting for every device, and eventually giving up on one.
 *
 * Driven through [SyncMaintenance] rather than by calling
 * [SyncService.collectTombstones] directly, because the pass is the contract:
 * it reconciles the cursor set against the devices auth holds and only then
 * takes the minimum. Calling the last step alone would test something no
 * caller does.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class TombstoneCollectionTest(
    @Autowired mockMvc: MockMvc,
    @Autowired objectMapper: ObjectMapper,
    @Autowired private val maintenance: SyncMaintenance,
    @Autowired private val signOut: InactiveDeviceSignOut,
    @Autowired private val devices: DeviceRepository,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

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
        deviceAId = "device-a-$run"
        deviceBId = "device-b-$run"
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        deviceA = api.enrol(apiKey, deviceAId)
        deviceB = api.enrol(apiKey, deviceBId)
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

    private fun goSilent(deviceId: String) {
        val stale = deviceRow(deviceId)
        stale.lastSeenAt = Instant.now().minus(365, ChronoUnit.DAYS)
        devices.save(stale)
    }

    /**
     * Whether the account still holds a tombstone, asked the way a device
     * would: pull the whole account from the beginning and see if one arrives.
     */
    private fun tombstonesFromScratch(token: String): Int =
        tombstonesIn(api.readJson(api.pull(token, "0")))

    private fun tombstonesIn(pulled: JsonNode): Int =
        pulled["snapshots"].count { it["deleted"].asBoolean() }

    @Test
    fun `a tombstone survives until every device has pulled it`() {
        purgedNote()
        api.pull(deviceA)

        maintenance.run()

        // B has never pulled, so the pass seeds its cursor at zero rather
        // than reading the account as having no devices behind.
        assertThat(tombstonesFromScratch(deviceB)).isEqualTo(1)
    }

    @Test
    fun `a tombstone is collected once every device has pulled it`() {
        purgedNote()
        api.pull(deviceA)
        api.pull(deviceB)

        maintenance.run()

        assertThat(tombstonesFromScratch(deviceA)).isEqualTo(0)
    }

    @Test
    fun `an inactive device stops holding tombstones back`() {
        api.pull(deviceB)
        purgedNote()
        api.pull(deviceA)
        goSilent(deviceBId)

        signOut.run()
        maintenance.run()

        // Without the sign-out, a phone left in a drawer would pin every
        // tombstone on the account forever -- and its cursor would outlive
        // it, so the pass has to drop that too before the minimum moves.
        assertThat(tombstonesFromScratch(deviceA)).isEqualTo(0)
        assertThat(devices.findAll().none { it.deviceId == deviceBId }).isTrue()
    }

    @Test
    fun `a signed-out device is no longer authorized`() {
        goSilent(deviceBId)

        signOut.run()

        assertThat(api.pull(deviceB).response.status).isEqualTo(401)
    }

    @Test
    fun `a device enrolled before a purge learns of it on its very first pull`() {
        // The case the seeding pass exists for: B holds no cursor at all when
        // the note is purged, so nothing but the seed stops the tombstone
        // being collected before B has ever asked.
        purgedNote()
        api.pull(deviceA)
        maintenance.run()

        val seen = api.readJson(api.pull(deviceB))

        assertThat(tombstonesIn(seen)).isEqualTo(1)
    }

    @Test
    fun `a device that pulled before a purge learns of it on the next one`() {
        val cursor = api.readJson(api.pull(deviceB))["next_cursor"]["value"].asString()
        purgedNote()
        api.pull(deviceA)
        maintenance.run()

        val seen = api.readJson(api.pull(deviceB, cursor))

        assertThat(tombstonesIn(seen)).isEqualTo(1)
    }
}
