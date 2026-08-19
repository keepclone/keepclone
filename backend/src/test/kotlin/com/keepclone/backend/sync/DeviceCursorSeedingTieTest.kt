package com.keepclone.backend.sync

import com.keepclone.backend.auth.DeviceRepository
import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.ObjectMapper
import java.time.Instant
import java.util.UUID

/**
 * Seeding pages by `created_at`, which is not unique.
 *
 * A page whose rows all share one instant used to leave the pass with
 * nowhere to resume from: asking again from that instant returns the same
 * page, and asking from after it steps over the rows never seen. It stopped,
 * and every later pass stopped in the same place, so the tail of that page
 * was never seeded at all. These drive the pass through exactly that shape.
 *
 * The batch size is two so the tie needs five devices rather than five
 * hundred. **Five and not three**: the unfixed pass reads one page, moves to
 * the tied instant, reads a second page and only then stops, so it seeds
 * somewhere between one and two pages' worth — and Postgres orders equal
 * keys arbitrarily, so which rows those are is not fixed. Anything at or
 * below twice the batch size can therefore pass by luck.
 */
@SpringBootTest(properties = ["keepclone.sync.maintenance-batch-size=2"])
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class DeviceCursorSeedingTieTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val reconciler: DeviceCursorReconciler,
    private val devices: DeviceRepository,
    private val deviceCursors: DeviceCursorsRepository,
    private val properties: SyncProperties,
    private val jdbc: JdbcClient,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    private lateinit var tied: List<UUID>

    /**
     * Far enough ahead that no row another test left behind can reach it.
     *
     * The seeding query is account-blind and the suite shares one database,
     * so the window has to be one only this test's devices fall inside. A
     * far-*past* instant would do the opposite and sweep up every device the
     * suite has ever enrolled.
     */
    private val tie: Instant = Instant.parse("2030-01-01T00:00:00Z")

    @BeforeEach
    fun setUp() {
        val run = System.nanoTime()
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        repeat(TIED_DEVICES) { api.enrol(apiKey, "tie-$it-$run") }

        tied = devices.findAll()
            .filter { it.deviceId.endsWith("-$run") }
            .map { device ->
                device.createdAt = tie
                devices.save(device).id
            }

        // Put the pass's window to start exactly on the tie, so the very
        // first page is already the one with nowhere to resume from.
        deviceCursors.recordDevicesSweptThrough(
            tie.plus(properties.seedWindowOverlap),
        )
    }

    @AfterEach
    fun restoreTheWatermark() {
        // A completed pass records `now` itself, so this only matters when
        // one did not: a watermark left in 2030 would make every later test's
        // seeding find nothing, and the failure would surface far from here.
        deviceCursors.recordDevicesSweptThrough(Instant.now())
    }

    private fun hasCursorRow(deviceRowId: UUID): Boolean = jdbc.sql(
        "select 1 from sync_device_cursors where device_id = :deviceId",
    )
        .param("deviceId", deviceRowId)
        .query(Int::class.java)
        .optional()
        .isPresent

    @Test
    fun `every device sharing one enrolment instant is seeded`() {
        reconciler.seedMissingCursors()

        assertThat(tied).hasSize(TIED_DEVICES)
        assertThat(tied.filter { hasCursorRow(it) }).isEqualTo(tied)
    }

    @Test
    fun `a tied instant no longer stops the pass short`() {
        reconciler.seedMissingCursors()

        // The watermark is only written where the pass reaches a short page,
        // so it moving off the tie is the pass saying it got to the end
        // rather than giving up in the middle of one.
        assertThat(deviceCursors.devicesSweptThrough()).isBefore(tie)
    }
}

/** Above twice the batch size — see the class comment for why that matters. */
private const val TIED_DEVICES = 5
