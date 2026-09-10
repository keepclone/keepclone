package com.keepclone.backend.attachment

import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.http.HttpStatus
import org.springframework.test.context.TestPropertySource
import org.springframework.test.web.servlet.MockMvc
import org.springframework.test.web.servlet.MvcResult
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.security.MessageDigest

/**
 * The blob store's wire contract, driven over HTTP the way the client will.
 *
 * The cap and the page size are lowered for this class. Their *values* are
 * configuration, and what is under test is the refusal and the paging -- so a
 * kilobyte proves as much as ten mebibytes would, without moving ten
 * mebibytes through the test's heap twice.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
@TestPropertySource(
    properties = [
        "keepclone.attachment.max-blob-size=1KB",
        "keepclone.attachment.list-page-size=2",
    ],
)
class AttachmentApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var deviceA: String
    private lateinit var deviceB: String

    @BeforeEach
    fun setUp() {
        val apiKey = api.readJson(api.createAccount())["api_key"].asString()
        deviceA = api.enrol(apiKey, "device-a")
        deviceB = api.enrol(apiKey, "device-b")
    }

    @Test
    fun `a blob is stored under the address its bytes hash to`() {
        val bytes = ciphertext("an encrypted image")

        val stored = api.uploadBlob(deviceA, sha256(bytes), bytes)

        assertThat(stored.response.status).isEqualTo(HttpStatus.CREATED.value())
        val body = api.readJson(stored)
        assertThat(body["ciphertext_hash"].asString()).isEqualTo(sha256(bytes))
        assertThat(body["size_bytes"].asInt()).isEqualTo(bytes.size)
    }

    @Test
    fun `a sibling device gets back the bytes that went in`() {
        val bytes = ciphertext("an encrypted voice memo")
        api.uploadBlob(deviceA, sha256(bytes), bytes)

        val fetched = api.downloadBlob(deviceB, sha256(bytes))

        assertThat(fetched.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(fetched.response.contentAsByteArray).isEqualTo(bytes)
    }

    @Test
    fun `the same bytes uploaded twice leave one row`() {
        val bytes = ciphertext("the same image on two notes")
        val hash = sha256(bytes)

        val first = api.uploadBlob(deviceA, hash, bytes)
        val second = api.uploadBlob(deviceB, hash, bytes)

        assertThat(first.response.status).isEqualTo(HttpStatus.CREATED.value())
        // 200 rather than 201: the account already held these bytes, so this
        // call stored nothing -- it only made the blob young again.
        assertThat(second.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(hashesIn(api.listBlobs(deviceA))).containsExactly(hash)
    }

    @Test
    fun `an upload naming the wrong address stores nothing`() {
        val bytes = ciphertext("bytes that are not what the url claims")
        val wrongAddress = sha256(ciphertext("something else entirely"))

        val refused = api.uploadBlob(deviceA, wrongAddress, bytes)

        assertThat(refused.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
        assertThat(errorIn(refused)).isEqualTo("hash_mismatch")
        assertThat(hashesIn(api.listBlobs(deviceA))).isEmpty()
    }

    @Test
    fun `an address that is not a hash is refused before anything is read`() {
        val refused = api.uploadBlob(deviceA, "not-a-hash", ciphertext("x"))

        assertThat(refused.response.status).isEqualTo(HttpStatus.BAD_REQUEST.value())
        assertThat(errorIn(refused)).isEqualTo("hash_malformed")
    }

    @Test
    fun `a hash the account does not hold answers the code that says re-upload`() {
        val absent = sha256(ciphertext("never uploaded"))

        val missing = api.downloadBlob(deviceA, absent)

        assertThat(missing.response.status).isEqualTo(HttpStatus.NOT_FOUND.value())
        // The code and not an empty body: this is what tells an uploading
        // device to send the bytes again rather than to retry the fetch.
        assertThat(errorIn(missing)).isEqualTo("blob_not_found")
    }

    @Test
    fun `a device cannot reach another account's blob by naming its hash`() {
        val bytes = ciphertext("someone else's attachment")
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        val stranger = api.enrolNewAccount("device-x")

        val reached = api.downloadBlob(stranger, sha256(bytes))

        assertThat(reached.response.status).isEqualTo(HttpStatus.NOT_FOUND.value())
        assertThat(hashesIn(api.listBlobs(stranger))).isEmpty()
    }

    @Test
    fun `an oversized upload is refused with the error shape and stores nothing`() {
        val tooBig = ByteArray(1025) { it.toByte() }

        val refused = api.uploadBlob(deviceA, sha256(tooBig), tooBig)

        assertThat(refused.response.status)
            .isEqualTo(HttpStatus.PAYLOAD_TOO_LARGE.value())
        // The body matters as much as the status. A refusal that reached the
        // client as a connection reset would look like a network failure and
        // be retried forever.
        assertThat(errorIn(refused)).isEqualTo("blob_too_large")
        assertThat(hashesIn(api.listBlobs(deviceA))).isEmpty()
    }

    @Test
    fun `an upload that lies about its length is refused all the same`() {
        val tooBig = ByteArray(1025) { it.toByte() }

        val refused =
            api.uploadBlob(deviceA, sha256(tooBig), tooBig, declaredLength = 10)

        // The guarantee is the bounded read, not the header: a client that
        // sends a wrong length, or a chunked body with none at all, must be
        // refused past the ceiling with nothing stored.
        assertThat(refused.response.status)
            .isEqualTo(HttpStatus.PAYLOAD_TOO_LARGE.value())
        assertThat(hashesIn(api.listBlobs(deviceA))).isEmpty()
    }

    @Test
    fun `a blob exactly at the ceiling is stored`() {
        val atTheLimit = ByteArray(1024) { it.toByte() }

        val stored = api.uploadBlob(deviceA, sha256(atTheLimit), atTheLimit)

        assertThat(stored.response.status).isEqualTo(HttpStatus.CREATED.value())
    }

    @Test
    fun `the listing pages, and a second page continues where the first ended`() {
        val hashes = (1..3)
            .map { ciphertext("attachment $it") }
            .onEach { api.uploadBlob(deviceA, sha256(it), it) }
            .map { sha256(it) }
            .sorted()

        val first = api.readJson(api.listBlobs(deviceA))
        val second =
            api.readJson(api.listBlobs(deviceA, first["next_after"].asString()))

        assertThat(hashesIn(first)).isEqualTo(hashes.take(2))
        assertThat(first["next_after"].asString()).isEqualTo(hashes[1])
        assertThat(hashesIn(second)).isEqualTo(hashes.drop(2))
        // Absent rather than null on the last page, so a caller reads a
        // missing value as "drained" without a second call to find out.
        assertThat(second.has("next_after")).isFalse()
    }

    @Test
    fun `a listing names a size without ever naming bytes`() {
        val bytes = ciphertext("an attachment with a known length")
        api.uploadBlob(deviceA, sha256(bytes), bytes)

        val listed =
            api.readJson(api.listBlobs(deviceA))["blobs"].values().single()

        assertThat(listed["size_bytes"].asInt()).isEqualTo(bytes.size)
        // Two properties and no third: the statement behind this never
        // selects `bytes`, and a listing that started carrying them would
        // drag an account's whole attachment storage through heap.
        assertThat(listed.size()).isEqualTo(2)
        assertThat(listed.has("ciphertext_hash")).isTrue()
    }

    @Test
    fun `an anonymous caller reaches no blob at all`() {
        val bytes = ciphertext("an attachment behind a token")
        api.uploadBlob(deviceA, sha256(bytes), bytes)

        val anonymous = api.getJson("/attachment/blobs")

        assertThat(anonymous.response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    /** Stand-in for a sealed payload; the server never looks inside either. */
    private fun ciphertext(marker: String) = marker.toByteArray()

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString(separator = "") { "%02x".format(it) }

    // `values()` rather than iterating the node: Jackson 3 gives JsonNode its
    // own `map`, which shadows the one on Iterable and returns a single value.
    private fun hashesIn(page: JsonNode): List<String> =
        page["blobs"].values().map { it["ciphertext_hash"].asString() }

    private fun hashesIn(result: MvcResult) = hashesIn(api.readJson(result))

    private fun errorIn(result: MvcResult) =
        api.readJson(result)["error"].asString()
}
