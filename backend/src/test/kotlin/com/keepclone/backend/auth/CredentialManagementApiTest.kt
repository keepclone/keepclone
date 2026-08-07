package com.keepclone.backend.auth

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

/**
 * The devices and keys screens, driven through the API they actually use.
 *
 * Both live under `/auth` because both are credentials
 * (`doc/adr/0025-backend-slices-own-their-tables.md`), which is also why the
 * last two tests here matter more than they look.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class CredentialManagementApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    @Test
    fun `a new account has one key, marked used once it has enrolled`() {
        val token = api.enrolNewAccount()

        val keys = api.readJson(api.listKeys(token))

        assertThat(keys.size()).isEqualTo(1)
        assertThat(keys[0]["last_used_at"].asString()).isNotBlank()
    }

    @Test
    fun `a minted key is usable and shows up in the list`() {
        val token = api.enrolNewAccount()

        val minted = api.readJson(api.mintKey(token))["api_key"].asString()
        val secondToken = api.enrol(minted, "device-b")

        assertThat(api.pull(secondToken).response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(api.readJson(api.listKeys(token)).size()).isEqualTo(2)
    }

    @Test
    fun `a key that has never enrolled anything reports no last used time`() {
        val token = api.enrolNewAccount()
        api.mintKey(token)

        val unused = api.readJson(api.listKeys(token)).last()

        // Null fields are omitted from the wire entirely, so "never used"
        // reaches the client as an absent key rather than an explicit null.
        assertThat(unused.has("last_used_at")).isFalse()
    }

    @Test
    fun `the devices list names the caller's own row`() {
        val token = api.enrolNewAccount("device-a")

        val devices = api.readJson(api.listDevices(token))

        assertThat(devices.size()).isEqualTo(1)
        assertThat(devices[0]["device_id"].asString()).isEqualTo("device-a")
        assertThat(devices[0]["current"].asBoolean()).isTrue()
    }

    @Test
    fun `the devices list carries no name, because names are a record`() {
        val token = api.enrolNewAccount()

        val device = api.readJson(api.listDevices(token))[0]

        assertThat(device.has("device_name")).isFalse()
    }

    @Test
    fun `a second device appears in the list and is not the current one`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val first = api.enrol(apiKey, "device-a")
        api.enrol(apiKey, "device-b")

        val devices = api.readJson(api.listDevices(first))

        assertThat(devices.size()).isEqualTo(2)
        val other = devices.single { it["device_id"].asString() == "device-b" }
        assertThat(other["current"].asBoolean()).isFalse()
    }

    @Test
    fun `revoking a device stops its token immediately`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val first = api.enrol(apiKey, "device-a")
        val second = api.enrol(apiKey, "device-b")
        val secondRow = api.readJson(api.listDevices(first))
            .single { it["device_id"].asString() == "device-b" }["id"].asString()

        val result = api.revokeDevice(first, secondRow)

        assertThat(result.response.status).isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(api.pull(second).response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
        assertThat(api.pull(first).response.status).isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `a device cannot revoke one belonging to another account`() {
        val mine = api.enrolNewAccount("device-a")
        val theirs = api.enrolNewAccount("device-b")
        val theirRow = api.readJson(api.listDevices(theirs))[0]["id"].asString()

        val result = api.revokeDevice(mine, theirRow)

        assertThat(result.response.status).isEqualTo(HttpStatus.NOT_FOUND.value())
        assertThat(api.pull(theirs).response.status).isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `a device cannot revoke a key belonging to another account`() {
        val mine = api.enrolNewAccount("device-a")
        val theirs = api.enrolNewAccount("device-b")
        val theirKey = api.readJson(api.listKeys(theirs))[0]["id"].asString()

        val result = api.revokeKey(mine, theirKey)

        assertThat(result.response.status).isEqualTo(HttpStatus.NOT_FOUND.value())
        assertThat(api.readJson(api.listKeys(theirs)).size()).isEqualTo(1)
    }

    // The two below guard a real hazard rather than restating the chain.
    // `/auth/enrol` is deliberately anonymous, so `/auth` is a mixed
    // prefix: a later `/auth/**` permitAll would leave every other test in
    // this file passing while handing an anonymous caller the account's
    // credentials.

    @Test
    fun `keys are not readable anonymously, though enrol shares their prefix`() {
        assertThat(api.getJson("/auth/keys").response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
        assertThat(api.postJson("/auth/keys", emptyMap()).response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `devices are not readable anonymously, though enrol shares their prefix`() {
        assertThat(api.getJson("/auth/devices").response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }
}
