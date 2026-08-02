package com.keepclone.backend.auth

import com.keepclone.backend.device.DeviceRepository
import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.http.HttpStatus
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.ObjectMapper
import java.util.UUID

@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class AuthApiTest(
    @Autowired mockMvc: MockMvc,
    @Autowired objectMapper: ObjectMapper,
    @Autowired private val devices: DeviceRepository,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    @Test
    fun `server info identifies the server without a token`() {
        val result = api.serverInfo()

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        val body = api.readJson(result)
        assertThat(body["service"].asString()).isEqualTo("keepclone")
        assertThat(body["registration_open"].asBoolean()).isTrue()
    }

    @Test
    fun `creating an account returns a key that exists only in that response`() {
        val result = api.createAccount()

        assertThat(result.response.status).isEqualTo(HttpStatus.CREATED.value())
        val body = api.readJson(result)
        assertThat(body["account_id"].asString()).isNotBlank()
        assertThat(body["api_key"].asString()).startsWith("kc_")
    }

    @Test
    fun `two accounts get different keys`() {
        val first = api.readJson(api.createAccount())["api_key"].asString()
        val second = api.readJson(api.createAccount())["api_key"].asString()

        assertThat(first).isNotEqualTo(second)
    }

    @Test
    fun `an api key enrols a device and yields a working token`() {
        val token = api.enrolNewAccount()

        assertThat(api.pull(token).response.status).isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `an unknown api key is rejected`() {
        val result = api.enrolResult("kc_not-a-real-key", "device-a")

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
        assertThat(api.readJson(result)["error"].asString()).isEqualTo("invalid_api_key")
    }

    @Test
    fun `a revoked api key can no longer enrol`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val token = api.enrol(apiKey, "device-a")
        val keyId = api.readJson(api.listKeys(token))[0]["id"].asString()

        api.revokeKey(token, keyId)

        val result = api.enrolResult(apiKey, "device-b")
        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `revoking a key leaves the devices it enrolled signed in`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val token = api.enrol(apiKey, "device-a")
        val keyId = api.readJson(api.listKeys(token))[0]["id"].asString()

        api.revokeKey(token, keyId)

        assertThat(api.pull(token).response.status).isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `enrolling twice from one device rotates its token instead of adding a row`() {
        val created = api.readJson(api.createAccount())
        val apiKey = created["api_key"].asString()
        val accountId = created["account_id"].asString()

        val first = api.enrol(apiKey, "device-a")
        val second = api.enrol(apiKey, "device-a")

        assertThat(second).isNotEqualTo(first)
        val stored = devices.findAll().filter { it.accountId.toString() == accountId }
        assertThat(stored).hasSize(1)
    }

    @Test
    fun `a rotated-away token stops working`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val first = api.enrol(apiKey, "device-a")
        api.enrol(apiKey, "device-a")

        assertThat(api.pull(first).response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `enrolling records which key let the device in`() {
        val created = api.readJson(api.createAccount())
        val accountId = UUID.fromString(created["account_id"].asString())
        val token = api.enrol(created["api_key"].asString(), "device-a")
        val keyId = api.readJson(api.listKeys(token))[0]["id"].asString()

        val device = devices.findAllByAccountId(accountId).single()

        assertThat(device.enrolledViaKeyId.toString()).isEqualTo(keyId)
    }

    @Test
    fun `an enrolment request without a device id is rejected`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()

        val result = api.postJson("/auth/enrol", mapOf("api_key" to apiKey))

        assertThat(result.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
    }
}
