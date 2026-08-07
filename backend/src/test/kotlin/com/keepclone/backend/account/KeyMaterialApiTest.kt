package com.keepclone.backend.account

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
 * The account's wrapped keyring over the wire.
 *
 * These tests exist mostly to pin what the server does *not* do: it does not
 * parse the document, does not judge it, and does not invent one when an
 * account has none (`doc/encryption.md`).
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class KeyMaterialApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    /** Shaped like the real thing, so a round trip proves something. */
    private val wrappedKeyring = """
        {"v":1,"wraps":[{"method":"recovery","kdf":{"alg":"hkdf-sha256"},
        "nonce":"7Ll5sMoLtWJVvQ0Xw7Ry4hK2mN8pQ3sT","keyring":"8f_Zx1yA"}]}
    """.trimIndent()

    @Test
    fun `key material comes back byte for byte`() {
        val token = api.enrolNewAccount()

        api.storeKeyMaterial(token, wrappedKeyring)

        val stored = api.readJson(api.readKeyMaterial(token))
        assertThat(stored["material_json"].asString()).isEqualTo(wrappedKeyring)
    }

    @Test
    fun `a second device reads what the first one stored`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val first = api.enrol(apiKey, "device-a")
        api.storeKeyMaterial(first, wrappedKeyring)

        val second = api.enrol(apiKey, "device-b")

        val fetched = api.readJson(api.readKeyMaterial(second))
        assertThat(fetched["material_json"].asString()).isEqualTo(wrappedKeyring)
    }

    @Test
    fun `key material the server could not parse is stored anyway`() {
        val token = api.enrolNewAccount()
        val notJson = "this is not a document the server understands {{{"

        api.storeKeyMaterial(token, notJson)

        assertThat(api.readJson(api.readKeyMaterial(token))["material_json"].asString())
            .isEqualTo(notJson)
    }

    @Test
    fun `an account with no key material says so instead of inventing any`() {
        val token = api.enrolNewAccount()

        val result = api.readKeyMaterial(token)

        assertThat(result.response.status).isEqualTo(HttpStatus.NOT_FOUND.value())
        assertThat(api.readJson(result)["error"].asString()).isEqualTo("no_key_material")
    }

    @Test
    fun `storing key material again replaces it`() {
        val token = api.enrolNewAccount()
        api.storeKeyMaterial(token, wrappedKeyring)

        val rewrapped = wrappedKeyring.replace("recovery", "passphrase")
        api.storeKeyMaterial(token, rewrapped)

        assertThat(api.readJson(api.readKeyMaterial(token))["material_json"].asString())
            .isEqualTo(rewrapped)
    }

    @Test
    fun `one account cannot read or overwrite another's key material`() {
        val mine = api.enrolNewAccount("device-a")
        val theirs = api.enrolNewAccount("device-b")
        api.storeKeyMaterial(theirs, wrappedKeyring)

        api.storeKeyMaterial(mine, "mine")

        assertThat(api.readJson(api.readKeyMaterial(mine))["material_json"].asString())
            .isEqualTo("mine")
        assertThat(api.readJson(api.readKeyMaterial(theirs))["material_json"].asString())
            .isEqualTo(wrappedKeyring)
    }

    @Test
    fun `an empty document is refused`() {
        val token = api.enrolNewAccount()

        val result = api.storeKeyMaterial(token, "")

        assertThat(result.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
    }

    @Test
    fun `a document too large to be a keyring is refused`() {
        val token = api.enrolNewAccount()

        val result = api.storeKeyMaterial(token, "x".repeat(16385))

        assertThat(result.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
    }

    @Test
    fun `reading key material requires a token`() {
        val result = api.getJson("/account/key-material", "not-a-token")

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `storing key material requires a token`() {
        val result = api.putJson("/account/key-material", mapOf("material_json" to "x"))

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }
}
