package com.keepclone.backend.attachment

import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.api.Assertions.assertThatThrownBy
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.extension.ExtendWith
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.Banner
import org.springframework.boot.WebApplicationType
import org.springframework.boot.builder.SpringApplicationBuilder
import org.springframework.boot.context.properties.EnableConfigurationProperties
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.test.context.TestConfiguration
import org.springframework.boot.test.system.CapturedOutput
import org.springframework.boot.test.system.OutputCaptureExtension
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.test.context.TestPropertySource
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.ObjectMapper

/**
 * The per-blob cap an operator may set, judged where the server starts.
 *
 * This class's own server runs at the highest cap, which has to start. A cap
 * past it is started in an application of its own that binds
 * [AttachmentProperties] and nothing else: the binding, and the start
 * failure Spring reports for it, are the server's, without a database whose
 * beans could fail first. A refusal is asserted on what the start logs,
 * because that is all an operator sees -- a message the binding wrapped
 * away would pass a test that only caught the exception.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
@TestPropertySource(properties = ["keepclone.attachment.max-blob-size=500MB"])
@ExtendWith(OutputCaptureExtension::class)
class AttachmentPropertiesTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    @Test
    fun `a cap at the highest value starts and is published in bytes`() {
        val body = api.readJson(api.serverInfo())

        assertThat(body["max_blob_bytes"].asLong()).isEqualTo(524_288_000L)
    }

    @Test
    fun `a cap of 4 GiB stops the server starting and says why`(
        output: CapturedOutput,
    ) {
        assertRefusedAtStart(cap = "4GB", output = output)
    }

    @Test
    fun `a cap one byte over the highest value stops the server starting`(
        output: CapturedOutput,
    ) {
        assertRefusedAtStart(cap = "524288001B", output = output)
    }

    @Test
    fun `a negative cap stops the server starting`(output: CapturedOutput) {
        assertRefusedAtStart(cap = "-1B", output = output)
    }

    private fun assertRefusedAtStart(cap: String, output: CapturedOutput) {
        assertThatThrownBy { startWith(cap).close() }

        assertThat(output).contains(
            "keepclone.attachment.max-blob-size may not be negative or " +
                "above 500MB",
        )
    }

    /**
     * Starts with [cap] as an argument, which outranks `application.yml` the
     * way the environment variable Compose passes does. A default property
     * would not: the shipped 10MB would win over it, and every cap would
     * start.
     */
    private fun startWith(cap: String) =
        SpringApplicationBuilder(TheCapAlone::class.java)
            .web(WebApplicationType.NONE)
            .bannerMode(Banner.Mode.OFF)
            .registerShutdownHook(false)
            .run("--keepclone.attachment.max-blob-size=$cap")
}

/**
 * Binds the cap the way the server does, and nothing else. A test
 * configuration, so the server's component scan leaves it out.
 */
@TestConfiguration(proxyBeanMethods = false)
@EnableConfigurationProperties(AttachmentProperties::class)
class TheCapAlone
