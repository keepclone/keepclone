package com.keepclone.backend.attachment

import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.beans.factory.annotation.Qualifier
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.test.context.TestConfiguration
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Bean
import org.springframework.context.annotation.Import
import org.springframework.context.annotation.Primary
import org.springframework.http.HttpStatus
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.test.context.TestPropertySource
import org.springframework.test.web.servlet.MockMvc
import org.springframework.test.web.servlet.MvcResult
import org.springframework.web.servlet.mvc.method.annotation.RequestMappingHandlerMapping
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The blob store's wire contract, driven over HTTP the way the client will.
 *
 * The cap is lowered for this class. Its *value* is configuration, and what
 * is under test is the refusal -- so a kilobyte proves as much as ten
 * mebibytes would, without moving ten mebibytes through the test's heap
 * twice.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class, AttachmentApiTest.SeamedBlobs::class)
@TestPropertySource(properties = ["keepclone.attachment.max-blob-size=1KB"])
class AttachmentApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    private val blobs: InterleavingInserts,
    @Qualifier("requestMappingHandlerMapping")
    private val handlerMapping: RequestMappingHandlerMapping,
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
    fun `a replayed upload stores nothing a second time`() {
        val bytes = ciphertext("an upload whose ack was lost")
        val hash = sha256(bytes)

        val first = api.uploadBlob(deviceA, hash, bytes)
        val replay = api.uploadBlob(deviceA, hash, bytes)

        assertThat(first.response.status).isEqualTo(HttpStatus.CREATED.value())
        // 200 rather than 201: the account already held these bytes, so this
        // call stored nothing.
        assertThat(replay.response.status).isEqualTo(HttpStatus.OK.value())
        assertThat(blobFigures(deviceA)).isEqualTo(1L to bytes.size.toLong())
    }

    @Test
    fun `an upload naming the wrong address stores nothing`() {
        val bytes = ciphertext("bytes that are not what the url claims")
        val wrongAddress = sha256(ciphertext("something else entirely"))

        val refused = api.uploadBlob(deviceA, wrongAddress, bytes)

        assertThat(refused.response.status)
            .isEqualTo(HttpStatus.BAD_REQUEST.value())
        assertThat(errorIn(refused)).isEqualTo("hash_mismatch")
        assertThat(blobFigures(deviceA)).isEqualTo(0L to 0L)
    }

    @Test
    fun `an address that is not a hash is refused before anything is read`() {
        val refused = api.uploadBlob(deviceA, "not-a-hash", ciphertext("x"))

        assertThat(refused.response.status)
            .isEqualTo(HttpStatus.BAD_REQUEST.value())
        assertThat(errorIn(refused)).isEqualTo("hash_malformed")
    }

    @Test
    fun `a hash the account never stored answers not found`() {
        val absent = sha256(ciphertext("never uploaded"))

        val missing = api.downloadBlob(deviceA, absent)

        assertThat(missing.response.status)
            .isEqualTo(HttpStatus.NOT_FOUND.value())
        // The code and not an empty body: a device has to tell this apart
        // from a deleted blob, which it stops asking for.
        assertThat(errorIn(missing)).isEqualTo("blob_not_found")
    }

    @Test
    fun `a device cannot reach another account's blob by naming its hash`() {
        val bytes = ciphertext("someone else's attachment")
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        val stranger = api.enrolNewAccount("device-x")

        val reached = api.downloadBlob(stranger, sha256(bytes))

        assertThat(reached.response.status)
            .isEqualTo(HttpStatus.NOT_FOUND.value())
        assertThat(blobFigures(stranger)).isEqualTo(0L to 0L)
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
        assertThat(blobFigures(deviceA)).isEqualTo(0L to 0L)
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
        // A phone marks a picture too large for good only on a 413 naming
        // this code; any other 413 it reads as a proxy's, and sends again.
        assertThat(errorIn(refused)).isEqualTo("blob_too_large")
        assertThat(blobFigures(deviceA)).isEqualTo(0L to 0L)
    }

    @Test
    fun `a blob exactly at the ceiling is stored`() {
        val atTheLimit = ByteArray(1024) { it.toByte() }

        val stored = api.uploadBlob(deviceA, sha256(atTheLimit), atTheLimit)

        assertThat(stored.response.status).isEqualTo(HttpStatus.CREATED.value())
    }

    @Test
    fun `server info publishes the configured ceiling in bytes`() {
        val body = api.readJson(api.serverInfo())

        assertThat(body["max_blob_bytes"].asLong()).isEqualTo(1024L)
    }

    @Test
    fun `a deleted blob is gone for every device, and counts nothing`() {
        val kept = ciphertext("a picture still on its note")
        val deleted = ciphertext("a picture taken off its note")
        api.uploadBlob(deviceA, sha256(kept), kept)
        api.uploadBlob(deviceA, sha256(deleted), deleted)

        val answer = api.deleteBlob(deviceA, sha256(deleted))

        assertThat(answer.response.status)
            .isEqualTo(HttpStatus.NO_CONTENT.value())
        val download = api.downloadBlob(deviceB, sha256(deleted))
        assertThat(download.response.status).isEqualTo(HttpStatus.GONE.value())
        // Not blob_not_found: that one tells a device to ask again later.
        assertThat(errorIn(download)).isEqualTo("blob_deleted")
        assertThat(blobFigures(deviceA)).isEqualTo(1L to kept.size.toLong())
        assertThat(api.downloadBlob(deviceB, sha256(kept)).response.status)
            .isEqualTo(HttpStatus.OK.value())
    }

    @Test
    fun `the deleted bytes uploaded again are refused and store nothing`() {
        val bytes = ciphertext("a picture a sibling has not heard is deleted")
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        api.deleteBlob(deviceA, sha256(bytes))

        val upload = api.uploadBlob(deviceB, sha256(bytes), bytes)

        assertThat(upload.response.status).isEqualTo(HttpStatus.GONE.value())
        assertThat(errorIn(upload)).isEqualTo("blob_deleted")
        assertThat(blobFigures(deviceA)).isEqualTo(0L to 0L)
        assertThat(api.downloadBlob(deviceA, sha256(bytes)).response.status)
            .isEqualTo(HttpStatus.GONE.value())
    }

    @Test
    fun `an address never stored takes a delete and refuses a later upload`() {
        val bytes = ciphertext("a picture removed before its upload went out")

        val answer = api.deleteBlob(deviceA, sha256(bytes))
        val upload = api.uploadBlob(deviceA, sha256(bytes), bytes)

        assertThat(answer.response.status)
            .isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(upload.response.status).isEqualTo(HttpStatus.GONE.value())
        assertThat(blobFigures(deviceA)).isEqualTo(0L to 0L)
    }

    @Test
    fun `deleting an address again answers the same`() {
        val bytes = ciphertext("a picture on a note two devices forget")
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        api.deleteBlob(deviceA, sha256(bytes))

        val repeat = api.deleteBlob(deviceB, sha256(bytes))

        assertThat(repeat.response.status)
            .isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(api.downloadBlob(deviceA, sha256(bytes)).response.status)
            .isEqualTo(HttpStatus.GONE.value())
    }

    @Test
    fun `a delete answered first refuses an upload past its checks`() {
        val bytes = ciphertext("a picture removed while its upload was out")
        val hash = sha256(bytes)
        val delete = AtomicReference<CompletableFuture<MvcResult>>()
        // Between the upload's look at the address and its insert, with the
        // account row held for the storage check. The delete runs on a thread
        // of its own and is awaited with a timeout: a delete that waited for
        // that row would never finish while this upload holds it.
        blobs.onceBeforeInsert {
            val deleting =
                CompletableFuture.supplyAsync { api.deleteBlob(deviceB, hash) }
            delete.set(deleting)
            deleting.get(5, TimeUnit.SECONDS)
        }

        val upload = api.uploadBlob(deviceA, hash, bytes)

        assertThat(delete.get().get().response.status)
            .isEqualTo(HttpStatus.NO_CONTENT.value())
        assertThat(upload.response.status).isEqualTo(HttpStatus.GONE.value())
        assertThat(blobFigures(deviceA)).isEqualTo(0L to 0L)
    }

    @Test
    fun `a delete reaches no other account's blob at the same address`() {
        val bytes = ciphertext("the same ciphertext under two accounts")
        val stranger = api.enrolNewAccount("device-x")
        api.uploadBlob(deviceA, sha256(bytes), bytes)
        api.uploadBlob(stranger, sha256(bytes), bytes)

        api.deleteBlob(stranger, sha256(bytes))

        assertThat(api.downloadBlob(deviceA, sha256(bytes)).response.status)
            .isEqualTo(HttpStatus.OK.value())
        assertThat(blobFigures(deviceA)).isEqualTo(1L to bytes.size.toLong())
    }

    @Test
    fun `a delete of an address that is not a hash is refused`() {
        val refused = api.deleteBlob(deviceA, "not-a-hash")

        assertThat(refused.response.status)
            .isEqualTo(HttpStatus.BAD_REQUEST.value())
        assertThat(errorIn(refused)).isEqualTo("hash_malformed")
    }

    @Test
    fun `the blob store answers one address, and nothing lists or proposes`() {
        val bytes = ciphertext("an attachment nobody may enumerate")
        api.uploadBlob(deviceA, sha256(bytes), bytes)

        val listing = api.getJson("/attachment/blobs", deviceA)

        assertThat(listing.response.status)
            .isEqualTo(HttpStatus.NOT_FOUND.value())
        // Every route the slice maps, so a listing or a proposal added back
        // under any path fails here rather than only the one tried above.
        assertThat(attachmentRoutes()).containsExactlyInAnyOrder(
            "PUT /attachment/blobs/{ciphertextHash}",
            "GET /attachment/blobs/{ciphertextHash}",
            "DELETE /attachment/blobs/{ciphertextHash}",
        )
    }

    @Test
    fun `an anonymous caller reaches no blob at all`() {
        val bytes = ciphertext("an attachment behind a token")
        api.uploadBlob(deviceA, sha256(bytes), bytes)

        val anonymous = api.getJson("/attachment/blobs/${sha256(bytes)}")

        assertThat(anonymous.response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    /** Stand-in for a sealed payload; the server never looks inside either. */
    private fun ciphertext(marker: String) = marker.toByteArray()

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString(separator = "") { "%02x".format(it) }

    /** The account's blob figures, as `GET /account/storage` answers them. */
    private fun blobFigures(token: String): Pair<Long, Long> {
        val figures: JsonNode = api.readJson(api.accountStorage(token))["blobs"]
        return figures["count"].asLong() to figures["bytes"].asLong()
    }

    private fun errorIn(result: MvcResult) =
        api.readJson(result)["error"].asString()

    private fun attachmentRoutes(): List<String> =
        handlerMapping.handlerMethods
            .filter { (_, method) ->
                method.beanType == AttachmentController::class.java
            }
            .keys
            .flatMap { info ->
                val paths =
                    checkNotNull(info.pathPatternsCondition).patternValues
                info.methodsCondition.methods.flatMap { verb ->
                    paths.map { path -> "$verb $path" }
                }
            }

    @TestConfiguration(proxyBeanMethods = false)
    class SeamedBlobs {

        /**
         * Takes precedence over the scanned repository, so an upload runs
         * through the seam without the production code knowing one exists.
         */
        @Bean
        @Primary
        fun interleavingInserts(jdbc: JdbcClient) = InterleavingInserts(jdbc)
    }

    /**
     * A repository that lets a test run a call inside an upload, after the
     * upload has looked at the address and before it inserts.
     */
    class InterleavingInserts(jdbc: JdbcClient) : BlobsRepository(jdbc) {

        private val pending = AtomicReference<(() -> Unit)?>(null)

        /** Runs [action] once, just before the next insert. */
        fun onceBeforeInsert(action: () -> Unit) = pending.set(action)

        override fun insert(
            accountId: UUID,
            ciphertextHash: String,
            bytes: ByteArray,
        ): BlobInsert {
            pending.getAndSet(null)?.invoke()
            return super.insert(accountId, ciphertextHash, bytes)
        }
    }
}
