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
import org.springframework.test.web.servlet.get
import tools.jackson.databind.ObjectMapper

/**
 * A server with a web client under it, the way the image puts one at
 * `/app/web` (`doc/adr/0037-web-is-a-supported-target.md` r4). The
 * directory here stands in for a real `flutter build web`: what these
 * tests are about is the two rails a page load has to pass, not what
 * Flutter emits.
 */
@SpringBootTest(
    properties = [
        "spring.web.resources.static-locations=classpath:/test-web-client/",
    ],
)
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class WebClientApiTest @Autowired constructor(
    private val mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
) {

    /** What a browser is: no token, and no `Keepclone-Api-Version`. */
    private val browser = ApiTestClient(mockMvc, objectMapper, apiVersion = null)

    @Test
    fun `a browser asking for the root is given the app`() {
        // MockMvc records a forward instead of following it, so what this
        // asserts is that the welcome-page mapping answered at all -- that
        // both rails stepped aside. The body itself is served over real
        // HTTP by `tool/smoke_test.py`.
        val result = mockMvc.get("/").andReturn()

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(result.response.forwardedUrl).isEqualTo("index.html")
    }

    @Test
    fun `a file of the client is served without a token or a version`() {
        val result = mockMvc.get("/flutter_bootstrap.js").andReturn()

        assertThat(result.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(result.response.contentAsString)
            .contains("useLocalCanvasKit")
    }

    @Test
    fun `what is served may be revalidated rather than downloaded again`() {
        // No output of `flutter build web` carries a content hash, so the
        // only way to tell a cached copy from a new one is to ask. Storing
        // it is fine -- `no-store` would re-download megabytes on every
        // reload -- and `Last-Modified` is what the 304 turns on.
        val result = mockMvc.get("/flutter_bootstrap.js").andReturn()

        assertThat(result.response.getHeader("Cache-Control"))
            .isEqualTo("no-cache")
        assertThat(result.response.getHeader("Last-Modified")).isNotNull()
    }

    @Test
    fun `the served page is cross-origin isolated`() {
        // The pair drift needs before it may open the origin private file
        // system rather than IndexedDB (ADR-0037 r3).
        val result = mockMvc.get("/flutter_bootstrap.js").andReturn()

        assertThat(result.response.getHeader("Cross-Origin-Opener-Policy"))
            .isEqualTo("same-origin")
        assertThat(result.response.getHeader("Cross-Origin-Embedder-Policy"))
            .isEqualTo("require-corp")
    }

    @Test
    fun `an unknown path is not answered with the app`() {
        // There is no router and no deep link
        // (`doc/adr/0009-no-router-until-needed.md`), so nothing rewrites a
        // path the build does not carry.
        val fromBrowser = mockMvc.get("/notes/some-note-id").andReturn()
        val fromClient = ApiTestClient(mockMvc, objectMapper)
            .getJson("/notes/some-note-id")

        // Which rail refuses depends on who asked: a browser declares no
        // version, so the floor answers first, and a client that declares
        // one falls past the positive list to
        // `anyRequest().authenticated()`. Neither is handed index.html.
        assertThat(fromBrowser.response.status)
            .isEqualTo(HttpStatus.UPGRADE_REQUIRED.value())
        assertThat(fromBrowser.response.forwardedUrl).isNull()
        assertThat(fromClient.response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `the version floor still refuses an API call that declares nothing`() {
        // The client's surface is exempt from the floor; the API is not.
        val result = browser.createAccount()

        assertThat(result.response.status)
            .isEqualTo(HttpStatus.UPGRADE_REQUIRED.value())
    }

    @Test
    fun `an API call with no token is still refused`() {
        val api = ApiTestClient(mockMvc, objectMapper)

        assertThat(api.getJson("/auth/devices").response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }
}
