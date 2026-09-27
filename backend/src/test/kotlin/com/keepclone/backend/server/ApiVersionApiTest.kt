package com.keepclone.backend.server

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
 * A server on the default floor, which accepts every client that declares a
 * version at all (`doc/adr/0029-api-version-negotiation.md`).
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class ApiVersionApiTest @Autowired constructor(
    private val mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    /** A client old enough to predate the header entirely. */
    private val headerless = ApiTestClient(mockMvc, objectMapper, apiVersion = null)

    @Test
    fun `server info reports what this server speaks and what it requires`() {
        val body = api.readJson(api.serverInfo())

        assertThat(body["api_version"].asInt()).isEqualTo(API_VERSION)
        assertThat(body["min_api_version"].asInt()).isEqualTo(1)
    }

    @Test
    fun `server info publishes the default blob ceiling in bytes`() {
        val body = api.readJson(api.serverInfo())

        assertThat(body["max_blob_bytes"].asLong()).isEqualTo(10_485_760L)
    }

    @Test
    fun `a client that declares no version is refused`() {
        // Below every floor by definition: there is no build carrying an
        // older contract that could have declared one.
        val result = headerless.createAccount()

        assertThat(result.response.status)
            .isEqualTo(HttpStatus.UPGRADE_REQUIRED.value())
    }

    @Test
    fun `the refusal names the floor and what this server speaks`() {
        val body = headerless.readJson(headerless.createAccount())

        assertThat(body["error"].asString()).isEqualTo("api_version_too_old")
        assertThat(body["min_api_version"].asInt()).isEqualTo(1)
        assertThat(body["api_version"].asInt()).isEqualTo(API_VERSION)
    }

    @Test
    fun `a client at the floor is served`() {
        assertThat(api.createAccount().response.status)
            .isEqualTo(HttpStatus.CREATED.value())
    }

    @Test
    fun `a client ahead of this server is served`() {
        // The floor is the only rule. A newer client is the ordinary state
        // during a rollout, and refusing it would be a second contract
        // nobody decided.
        val newer = ApiTestClient(mockMvc, objectMapper, apiVersion = API_VERSION + 5)

        assertThat(newer.createAccount().response.status)
            .isEqualTo(HttpStatus.CREATED.value())
    }

    @Test
    fun `server info stays reachable by a client that declares nothing`() {
        // The endpoint carrying the explanation is exempt: enforcing the
        // floor on it would lock out exactly the client that needs to read
        // it (ADR-0029 §3).
        val result = headerless.serverInfo()

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(headerless.readJson(result)["min_api_version"].asInt())
            .isEqualTo(1)
    }

    @Test
    fun `the health probe stays reachable by anything`() {
        // A liveness probe is the operator's business, not a client's.
        val result = headerless.getJson("/actuator/health")

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `a missing token is still a 401, not a 426`() {
        // The version filter runs before authentication, so this asserts it
        // steps aside rather than swallowing the anonymous rules T009 set.
        val result = api.getJson("/auth/devices")

        assertThat(result.response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }
}

/**
 * A server whose operator has raised the floor to retire a broken client
 * build -- the lever ADR-0029 §5 exists for.
 */
@SpringBootTest(properties = ["keepclone.server.api.min-version=2"])
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class RaisedApiFloorTest @Autowired constructor(
    private val mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    @Test
    fun `server info advertises the raised floor`() {
        val body = api.readJson(api.serverInfo())

        assertThat(body["min_api_version"].asInt()).isEqualTo(2)
        assertThat(body["api_version"].asInt()).isEqualTo(API_VERSION)
    }

    @Test
    fun `a client below the raised floor is refused`() {
        val result = api.createAccount()

        assertThat(result.response.status)
            .isEqualTo(HttpStatus.UPGRADE_REQUIRED.value())
        assertThat(api.readJson(result)["min_api_version"].asInt()).isEqualTo(2)
    }

    @Test
    fun `an authenticated route is refused before the token is even read`() {
        // Whatever this token is, the client is too old to be told about it.
        val result = api.getJson("/auth/devices", token = "any-token")

        assertThat(result.response.status)
            .isEqualTo(HttpStatus.UPGRADE_REQUIRED.value())
    }

    @Test
    fun `a client at the raised floor is served`() {
        val current = ApiTestClient(mockMvc, objectMapper, apiVersion = 2)

        assertThat(current.createAccount().response.status)
            .isEqualTo(HttpStatus.CREATED.value())
    }
}
