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
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.Executors

/**
 * The account's wrapped keyring over the wire.
 *
 * These tests exist mostly to pin what the server does *not* do: it does not
 * parse the document, does not judge it, does not invent one when an account
 * has none, and does not let one device's adoption overwrite another's
 * (`doc/encryption.md`).
 *
 * The one thing it does decide is whether an account may be adopted at all,
 * and it decides that from `accounts.last_seq` -- never by reading, counting
 * or parsing a record
 * (`doc/adr/0001-server-never-reads-note-content.md`).
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class KeyMaterialApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val keyMaterial: KeyMaterialService,
    /**
     * The only way to reach the damaged state: an operator's restore is what
     * loses the row in the wild, and no endpoint deletes key material -- so
     * the test that has to arrive there deletes its own account's row
     * directly.
     */
    private val keyMaterialRows: KeyMaterialRepository,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)

    /** One push, so the account's `last_seq` leaves 0. */
    private fun aSnapshot(): String = """
        {"snapshots":[{"client_change_id":"${UUID.randomUUID()}",
           "record_id":"${UUID.randomUUID()}","content_json":"{}",
           "kind":"delta"}]}
    """.trimIndent()

    /** Shaped like the real thing, so a round trip proves something. */
    private val wrappedKeyring = """
        {"v":1,"wraps":[{"method":"recovery","kdf":{"alg":"hkdf-sha256"},
        "nonce":"7Ll5sMoLtWJVvQ0Xw7Ry4hK2mN8pQ3sT","keyring":"8f_Zx1yA"}]}
    """.trimIndent()

    @Test
    fun `key material comes back byte for byte`() {
        val token = api.enrolNewAccount()

        api.createKeyMaterial(token, wrappedKeyring)

        val stored = api.readJson(api.readKeyMaterial(token))
        assertThat(stored["material_json"].asString()).isEqualTo(wrappedKeyring)
    }

    @Test
    fun `adopting an account answers 204`() {
        val token = api.enrolNewAccount()

        val result = api.createKeyMaterial(token, wrappedKeyring)

        assertThat(result.response.status).isEqualTo(HttpStatus.NO_CONTENT.value())
    }

    @Test
    fun `a second device reads what the first one stored`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        val first = api.enrol(apiKey, "device-a")
        api.createKeyMaterial(first, wrappedKeyring)

        val second = api.enrol(apiKey, "device-b")

        val fetched = api.readJson(api.readKeyMaterial(second))
        assertThat(fetched["material_json"].asString()).isEqualTo(wrappedKeyring)
    }

    @Test
    fun `key material the server could not parse is stored anyway`() {
        val token = api.enrolNewAccount()
        val notJson = "this is not a document the server understands {{{"

        api.createKeyMaterial(token, notJson)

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
    fun `a second adoption is refused and changes nothing`() {
        val token = api.enrolNewAccount()
        api.createKeyMaterial(token, wrappedKeyring)

        val result = api.createKeyMaterial(token, "a keyring nobody else can open")

        assertThat(result.response.status).isEqualTo(HttpStatus.CONFLICT.value())
        assertThat(api.readJson(result)["error"].asString())
            .isEqualTo("key_material_exists")
        assertThat(api.readJson(api.readKeyMaterial(token))["material_json"].asString())
            .isEqualTo(wrappedKeyring)
    }

    /**
     * The one case that has to reach past the HTTP boundary: MockMvc runs a
     * request on the calling thread, so two adoptions can only be made to
     * overlap by calling the service from two of them.
     */
    @Test
    fun `two devices adopting at once leave exactly one keyring`() {
        val accountId = UUID.fromString(
            api.readJson(api.createAccount())["account_id"].asString(),
        )
        val documents = listOf("keyring from device a", "keyring from device b")
        val start = CyclicBarrier(documents.size)
        val threads = Executors.newFixedThreadPool(documents.size)

        // Nothing here reads before it writes: a check followed by a save
        // would let both through, because neither transaction can see the
        // other's uncommitted row.
        val stored = documents.map { document ->
            threads.submit(
                Callable {
                    start.await()
                    try {
                        keyMaterial.create(accountId, document)
                        document
                    } catch (refused: KeyMaterialExistsException) {
                        null
                    }
                },
            )
        }.mapNotNull { it.get() }
        threads.shutdown()

        assertThat(stored).hasSize(1)
        assertThat(keyMaterial.read(accountId)).isEqualTo(stored.single())
    }

    @Test
    fun `an account that has written cannot be adopted`() {
        val token = api.enrolNewAccount()
        api.push(token, aSnapshot())

        val result = api.createKeyMaterial(token, wrappedKeyring)

        assertThat(result.response.status).isEqualTo(HttpStatus.CONFLICT.value())
        assertThat(api.readJson(result)["error"].asString())
            .isEqualTo("account_has_records")
    }

    @Test
    fun `and the refusal leaves it as keyless as it was`() {
        val token = api.enrolNewAccount()
        api.push(token, aSnapshot())

        api.createKeyMaterial(token, wrappedKeyring)

        assertThat(api.readKeyMaterial(token).response.status)
            .isEqualTo(HttpStatus.NOT_FOUND.value())
    }

    /**
     * The rule has to cost nothing a real client does, and creating an
     * account and enrolling devices into it is the whole of what happens
     * before adoption -- none of it allocates a sequence.
     */
    @Test
    fun `enrolling devices does not make an account unadoptable`() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        api.enrol(apiKey, "device-a")

        val result = api.createKeyMaterial(api.enrol(apiKey, "device-b"), wrappedKeyring)

        assertThat(result.response.status).isEqualTo(HttpStatus.NO_CONTENT.value())
    }

    /** An abandoned first attempt writes nothing, so the retry still adopts. */
    @Test
    fun `a retried adoption still adopts`() {
        val token = api.enrolNewAccount()

        val abandoned = api.createKeyMaterial(token, "")
        val retried = api.createKeyMaterial(token, wrappedKeyring)

        assertThat(abandoned.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
        assertThat(retried.response.status).isEqualTo(HttpStatus.NO_CONTENT.value())
    }

    /**
     * The damaged state and the way out of it: an operator restored a backup
     * that did not carry `account_key_material`, and the device that still
     * holds the keyring puts it back (`doc/security.md`).
     */
    @Test
    fun `a device puts back keys the server lost, on an account with records`() {
        val created = api.readJson(api.createAccount())
        val accountId = UUID.fromString(created["account_id"].asString())
        val token = api.enrol(created["api_key"].asString(), "device-a")
        api.createKeyMaterial(token, wrappedKeyring)
        api.push(token, aSnapshot())
        keyMaterialRows.deleteById(accountId)

        val result = api.restoreKeyMaterial(token, wrappedKeyring)

        assertThat(result.response.status).isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(api.readJson(api.readKeyMaterial(token))["material_json"].asString())
            .isEqualTo(wrappedKeyring)
    }

    @Test
    fun `a repair racing one that already landed is told so, and changes nothing`() {
        val token = api.enrolNewAccount()
        api.push(token, aSnapshot())
        api.restoreKeyMaterial(token, wrappedKeyring)

        val result = api.restoreKeyMaterial(token, "a keyring nobody else can open")

        assertThat(result.response.status).isEqualTo(HttpStatus.CONFLICT.value())
        assertThat(api.readJson(result)["error"].asString())
            .isEqualTo("key_material_exists")
        assertThat(api.readJson(api.readKeyMaterial(token))["material_json"].asString())
            .isEqualTo(wrappedKeyring)
    }

    @Test
    fun `putting keys back requires a token`() {
        val result = api.postJson(
            "/account/key-material:restore",
            mapOf("material_json" to "x"),
        )

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `a rewrap replaces what the account had`() {
        val token = api.enrolNewAccount()
        api.createKeyMaterial(token, wrappedKeyring)

        val rewrapped = wrappedKeyring.replace("recovery", "passphrase")
        val result = api.replaceKeyMaterial(token, rewrapped)

        assertThat(result.response.status).isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(api.readJson(api.readKeyMaterial(token))["material_json"].asString())
            .isEqualTo(rewrapped)
    }

    @Test
    fun `a rewrap of an account with no keys is refused and stores nothing`() {
        val token = api.enrolNewAccount()

        val result = api.replaceKeyMaterial(token, wrappedKeyring)

        assertThat(result.response.status).isEqualTo(HttpStatus.NOT_FOUND.value())
        assertThat(api.readJson(result)["error"].asString()).isEqualTo("no_key_material")
        assertThat(api.readKeyMaterial(token).response.status)
            .isEqualTo(HttpStatus.NOT_FOUND.value())
    }

    @Test
    fun `one account cannot read or overwrite another's key material`() {
        val mine = api.enrolNewAccount("device-a")
        val theirs = api.enrolNewAccount("device-b")
        api.createKeyMaterial(theirs, wrappedKeyring)

        api.createKeyMaterial(mine, "mine")

        assertThat(api.readJson(api.readKeyMaterial(mine))["material_json"].asString())
            .isEqualTo("mine")
        assertThat(api.readJson(api.readKeyMaterial(theirs))["material_json"].asString())
            .isEqualTo(wrappedKeyring)
    }

    @Test
    fun `an empty document is refused`() {
        val token = api.enrolNewAccount()

        val result = api.createKeyMaterial(token, "")

        assertThat(result.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
    }

    @Test
    fun `a document too large to be a keyring is refused`() {
        val token = api.enrolNewAccount()

        val result = api.createKeyMaterial(token, "x".repeat(16385))

        assertThat(result.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
    }

    @Test
    fun `reading key material requires a token`() {
        val result = api.getJson("/account/key-material", "not-a-token")

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `adopting an account requires a token`() {
        val result = api.postJson("/account/key-material", mapOf("material_json" to "x"))

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    @Test
    fun `rewrapping requires a token`() {
        val result = api.putJson("/account/key-material", mapOf("material_json" to "x"))

        assertThat(result.response.status).isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }
}
