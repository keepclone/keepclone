package com.keepclone.backend.config

import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.http.HttpStatus
import org.springframework.test.web.servlet.MockMvc
import org.springframework.test.web.servlet.options

/**
 * A deployment whose app is served on an origin of its own, which is the
 * shape the compose stack brings up
 * (`doc/architecture/deployment.md`).
 *
 * What a browser does before it calls this API cross-origin is send an
 * `OPTIONS` carrying no token and no `Keepclone-Api-Version`. That it is
 * answered at all is the claim: the preflight runs ahead of both filters
 * that would refuse it.
 */
@SpringBootTest(properties = ["keepclone.web.url=http://localhost:9090"])
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class CorsApiTest @Autowired constructor(
    private val mockMvc: MockMvc,
) {

    @Test
    fun `a preflight from the configured origin is allowed`() {
        val result = preflight(
            origin = "http://localhost:9090",
            headers = "authorization,content-type,keepclone-api-version," +
                "keepclone-log-id,keepclone-log-seen",
        )

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(result.response.getHeader("Access-Control-Allow-Origin"))
            .isEqualTo("http://localhost:9090")
        assertThat(result.response.getHeader("Access-Control-Allow-Methods"))
            .contains("POST")
        val allowed =
            result.response.getHeader("Access-Control-Allow-Headers").orEmpty()
        assertThat(allowed.lowercase())
            .contains("authorization")
            .contains("keepclone-api-version")
            .contains("keepclone-log-id")
            .contains("keepclone-log-seen")
    }

    @Test
    fun `a preflight from any other origin is not`() {
        val result = preflight(
            origin = "http://evil.example",
            headers = "authorization",
        )

        assertThat(result.response.status)
            .isEqualTo(HttpStatus.FORBIDDEN.value())
        assertThat(result.response.getHeader("Access-Control-Allow-Origin"))
            .isNull()
    }

    private fun preflight(origin: String, headers: String) =
        mockMvc.options("/sync/push") {
            header("Origin", origin)
            header("Access-Control-Request-Method", "POST")
            header("Access-Control-Request-Headers", headers)
        }.andReturn()
}
