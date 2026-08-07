package com.keepclone.backend.auth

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
import java.time.Duration
import java.time.Instant

/**
 * The sweep that gives up on devices which stopped reporting.
 *
 * It has no HTTP trigger -- it is a scheduled job -- so the service is called
 * directly, but what it did is asserted through the API, because "signed out"
 * means the token no longer authenticates.
 *
 * The one-hour threshold is set here rather than left at its 90-day default so
 * that a device backdated by two hours is inside it. That also makes this test
 * the rail on the property name: bind `inactive-after` under any other prefix
 * and the default comes back, the backdated device survives, and this fails.
 */
@SpringBootTest(properties = ["keepclone.auth.device.inactive-after=1h"])
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class InactiveDeviceSignOutTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val service: DeviceService,
    private val devices: DeviceRepository,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    private lateinit var silentToken: String
    private lateinit var activeToken: String
    private lateinit var silentDeviceId: String

    @BeforeEach
    fun setUp() {
        // The sweep is account-blind by design, and the Postgres container is
        // reused, so an earlier run's devices are old enough to count. Sweeping
        // first makes the counts below about this test's devices only.
        service.signOutInactive()

        val run = System.nanoTime()
        silentDeviceId = "silent-$run"
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        silentToken = api.enrol(apiKey, silentDeviceId)
        activeToken = api.enrol(apiKey, "active-$run")
    }

    private fun fallSilent(deviceId: String) {
        val device = devices.findAll().first { it.deviceId == deviceId }
        device.lastSeenAt = Instant.now().minus(Duration.ofHours(2))
        devices.save(device)
    }

    @Test
    fun `a device silent past the threshold is signed out`() {
        fallSilent(silentDeviceId)

        val signedOut = service.signOutInactive()

        assertThat(signedOut).isEqualTo(1)
        assertThat(api.listDevices(silentToken).response.status).isEqualTo(401)
    }

    @Test
    fun `a device that reported recently keeps its token`() {
        fallSilent(silentDeviceId)

        service.signOutInactive()

        assertThat(api.listDevices(activeToken).response.status).isEqualTo(200)
    }

    @Test
    fun `a sweep with nothing silent signs out nothing`() {
        assertThat(service.signOutInactive()).isZero()
    }
}
