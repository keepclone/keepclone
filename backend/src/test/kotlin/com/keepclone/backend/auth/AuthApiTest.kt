package com.keepclone.backend.auth

import com.keepclone.backend.device.DeviceRepository
import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.context.annotation.Import
import org.springframework.http.HttpStatus
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.ObjectMapper

@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class AuthApiTest(
    @Autowired mockMvc: MockMvc,
    @Autowired objectMapper: ObjectMapper,
    @Autowired private val devices: DeviceRepository,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var email: String

    @BeforeEach
    fun setUp() {
        email = "user-${System.nanoTime()}@example.test"
    }

    @Test
    fun `register creates an account`() {
        val result = api.register(email, "correct horse battery")

        assertThat(result.response.status).isEqualTo(HttpStatus.CREATED.value())
        assertThat(api.readJson(result)["email"].asString()).isEqualTo(email)
    }

    @Test
    fun `registering the same email twice is rejected`() {
        api.register(email, "correct horse battery")

        val result = api.register(email, "another password")

        assertThat(result.response.status).isEqualTo(HttpStatus.CONFLICT.value())
        assertThat(api.readJson(result)["error"].asString()).isEqualTo("email_already_registered")
    }

    @Test
    fun `email is treated case-insensitively`() {
        api.register(email, "correct horse battery")

        val token = api.login(email.uppercase(), "correct horse battery", "device-a")

        assertThat(token).isNotBlank()
    }

    @Test
    fun `login with a wrong password is rejected`() {
        api.register(email, "correct horse battery")

        val result = api.postJson(
            "/auth/login",
            mapOf("email" to email, "password" to "wrong", "device_id" to "device-a"),
        )

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
        assertThat(api.readJson(result)["error"].asString()).isEqualTo("invalid_credentials")
    }

    @Test
    fun `login for an unknown email is rejected the same way as a wrong password`() {
        val result = api.postJson(
            "/auth/login",
            mapOf(
                "email" to "nobody-${System.nanoTime()}@example.test",
                "password" to "some password",
                "device_id" to "device-a",
            ),
        )

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
        assertThat(api.readJson(result)["error"].asString()).isEqualTo("invalid_credentials")
    }

    @Test
    fun `logging in twice from one device rotates its token instead of adding a row`() {
        val accountId = api.readJson(api.register(email, "correct horse battery"))["account_id"].asString()

        val first = api.login(email, "correct horse battery", "device-a", "Pixel 8")
        val second = api.login(email, "correct horse battery", "device-a")

        assertThat(second).isNotEqualTo(first)
        val stored = devices.findAll().filter { it.accountId.toString() == accountId }
        assertThat(stored).hasSize(1)
        // The name from the first login survives a login that omits it.
        assertThat(stored.single().deviceName).isEqualTo("Pixel 8")
    }

    @Test
    fun `a rotated-away token stops working`() {
        api.register(email, "correct horse battery")
        val first = api.login(email, "correct horse battery", "device-a")
        api.login(email, "correct horse battery", "device-a")

        val result = api.pull(first)

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `a short password is rejected`() {
        val result = api.postJson(
            "/auth/register",
            mapOf("email" to email, "password" to "short"),
        )

        assertThat(result.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
    }
}
