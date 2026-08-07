package com.keepclone.backend.auth

import com.keepclone.backend.account.RegistrationService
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
 * A server whose operator has closed registration, which is what any publicly
 * reachable deployment should be (`doc/adr/0004-registration-is-open.md`).
 */
@SpringBootTest(properties = ["keepclone.account.registration.open=false"])
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class ClosedRegistrationApiTest(
    @Autowired mockMvc: MockMvc,
    @Autowired objectMapper: ObjectMapper,
    @Autowired private val registration: RegistrationService,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    @Test
    fun `server info advertises that registration is closed`() {
        val body = api.readJson(api.serverInfo())

        assertThat(body["registration_open"].asBoolean()).isFalse()
    }

    @Test
    fun `creating an account is refused`() {
        val result = api.createAccount()

        assertThat(result.response.status).isEqualTo(HttpStatus.FORBIDDEN.value())
        assertThat(api.readJson(result)["error"].asString())
            .isEqualTo("registration_closed")
    }

    @Test
    fun `a key handed out by the operator still enrols`() {
        // The operator provisioning an account out of band. The flag gates
        // account creation over HTTP, never enrolment.
        val apiKey = registration.register().apiKey

        assertThat(api.enrol(apiKey, "device-closed-reg")).isNotBlank()
    }
}
