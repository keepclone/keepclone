package com.keepclone.backend.sync

import com.keepclone.backend.auth.DeviceRepository
import com.keepclone.backend.auth.InactiveDeviceSignOut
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
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID

/**
 * A tombstone exists only to tell siblings a note is gone, so it may be
 * dropped once they have all heard. These cover what makes that terminate:
 * waiting for every device, eventually giving up on one, and reading an
 * account with no device left as one where every sibling has heard.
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
class TombstoneCollectionTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val maintenance: SyncMaintenance,
    private val signOut: InactiveDeviceSignOut,
    private val devices: DeviceRepository,
    private val deviceCursors: DeviceCursorsRepository,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    private lateinit var accountId: UUID
    private lateinit var deviceA: String
    private lateinit var deviceB: String

    // Kept so a test can enrol a device the account did not start with. It
    // outlives every device it issued, which is what makes an account
    // recoverable after the last of them is signed out (`doc/recovery.md`).
    private lateinit var apiKey: String

    // Device ids must be unique per test: the schema scopes them per account,
    // but these tests look rows up across the whole table.
    private lateinit var deviceAId: String
    private lateinit var deviceBId: String
    private lateinit var deviceCId: String

    @BeforeEach
    fun setUp() {
        val run = System.nanoTime()
        deviceAId = "device-a-$run"
        deviceBId = "device-b-$run"
        deviceCId = "device-c-$run"
        apiKey = api.readJson(api.createAccount())["api_key"].asString()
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
               "record_id":"$recordId","content_json":"{}",
               "kind":"delta"}]}""",
        )
        api.purgeRecord(deviceA, recordId, APPLIED_EVERY_ROW)
        return recordId
    }

    private fun goSilent(deviceId: String) {
        val stale = deviceRow(deviceId)
        stale.lastSeenAt = Instant.now().minus(365, ChronoUnit.DAYS)
        devices.save(stale)
    }

    /**
     * Puts a device's enrolment far enough in the past that the seeding step
     * no longer looks that far back.
     *
     * The seed window reaches back a fixed overlap before the watermark, so
     * a device older than that is one the pass will not re-seed however many
     * times it runs. That is how a device auth still holds ends up with no
     * cursor, which is the state these tests need.
     */
    private fun ageOutOfTheSeedWindow(deviceId: String) {
        val old = deviceRow(deviceId)
        old.createdAt = Instant.now().minus(365, ChronoUnit.DAYS)
        devices.save(old)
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

    @Test
    fun `an account with no device left has its tombstones collected`() {
        purgedNote()
        api.pull(deviceA)
        goSilent(deviceAId)
        goSilent(deviceBId)

        signOut.run()
        maintenance.run()

        // Otherwise the sign-out inverts its own purpose: it exists to stop a
        // phone in a drawer pinning tombstones forever, and signing the last
        // one out would make them permanent because nothing is left to
        // advance the minimum.
        //
        // Asserted through a device that enrols afterwards because that is
        // the only way back into an account with no device
        // (`doc/recovery.md`), and it needs no tombstone: it re-reads the log
        // from the start and finds deletions by absence.
        val deviceC = api.enrol(apiKey, deviceCId)
        assertThat(tombstonesFromScratch(deviceC)).isEqualTo(0)
    }

    @Test
    fun `a push for a record whose tombstone was collected is stored`() {
        // Past collection the server no longer knows the record was
        // deleted, so nothing refuses the push: ADR-0013's resurrection.
        val recordId = purgedNote()
        api.pull(deviceA)
        api.pull(deviceB)
        maintenance.run()
        val edit = UUID.randomUUID()

        val ack = api.readJson(
            api.push(
                deviceB,
                """{"snapshots":[{"client_change_id":"$edit",
                   "record_id":"$recordId","content_json":"{}",
                   "kind":"delta"}]}""",
            ),
        )

        assertThat(ack["rejected"]).isEmpty()
        assertThat(ack["seq_by_client_change_id"].has(edit.toString())).isTrue()
    }

    @Test
    fun `a device the seeding step cannot reach still holds a tombstone`() {
        purgedNote()

        // This pass is what moves `devices_swept_through` off the epoch that
        // V1 seeds it at. Without it the seed window still reaches back
        // before every device ever enrolled, so the cursors dropped below
        // would simply be seeded again and the test would pass for the wrong
        // reason. It collects nothing: the seeded cursors sit at 0.
        maintenance.run()
        ageOutOfTheSeedWindow(deviceAId)
        ageOutOfTheSeedWindow(deviceBId)
        deviceCursors.forget(
            listOf(deviceRow(deviceAId).id, deviceRow(deviceBId).id),
        )

        maintenance.run()

        // The cursor set is empty and auth still holds both devices, so the
        // two sources disagree and nothing is collected. That is why an
        // empty cursor set is confirmed with auth rather than read as
        // "nobody left to wait for": a missing cursor means the derived
        // state has not caught up, not that nobody is waiting.
        assertThat(tombstonesFromScratch(deviceA)).isEqualTo(1)
    }
}
