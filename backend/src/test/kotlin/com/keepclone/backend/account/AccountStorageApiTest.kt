package com.keepclone.backend.account

import com.keepclone.backend.support.APPLIED_EVERY_ROW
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
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.security.MessageDigest
import java.util.UUID

/**
 * What an account is storing, over the wire.
 *
 * Every figure here is arithmetic on things the test put there itself, which
 * is the only way to tell a blind sum from a plausible one: a byte count that
 * merely looks right would pass an assertion against a constant nobody
 * derived.
 *
 * The two contributions come from two slices and are asserted separately as
 * well as summed, because that separation is the wire contract -- a user
 * looking at a full account has to see which half is growing.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class AccountStorageApiTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var deviceA: String

    @BeforeEach
    fun setUp() {
        deviceA = api.enrolNewAccount("device-a")
    }

    @Test
    fun `a fresh account reads zero rather than nothing`() {
        val storage = storageOf(deviceA)

        // `sum` over no rows is null, and a null field is dropped from the
        // JSON entirely by `non_null` inclusion -- so without the coalesce
        // behind these an empty account would answer with a missing figure
        // and a client would have to guess what that meant.
        assertThat(storage["snapshots"]["count"].asLong()).isZero()
        assertThat(storage["snapshots"]["bytes"].asLong()).isZero()
        assertThat(storage["blobs"]["count"].asLong()).isZero()
        assertThat(storage["blobs"]["bytes"].asLong()).isZero()
        assertThat(storage["total_bytes"].asLong()).isZero()
    }

    @Test
    fun `the figures move by exactly what was stored`() {
        push(deviceA, shortPayload)
        push(deviceA, longPayload)
        val blob = ciphertext("an encrypted attachment")
        api.uploadBlob(deviceA, sha256(blob), blob)

        val storage = storageOf(deviceA)

        val pushedBytes = (shortPayload.length + longPayload.length).toLong()
        assertThat(storage["snapshots"]["count"].asLong()).isEqualTo(2)
        assertThat(storage["snapshots"]["bytes"].asLong())
            .isEqualTo(pushedBytes)
        assertThat(storage["blobs"]["count"].asLong()).isEqualTo(1)
        assertThat(storage["blobs"]["bytes"].asLong())
            .isEqualTo(blob.size.toLong())
        assertThat(storage["total_bytes"].asLong())
            .isEqualTo(pushedBytes + blob.size)
    }

    @Test
    fun `a purge takes the figures back down by what it removed`() {
        val purged = push(deviceA, longPayload)
        push(deviceA, shortPayload)

        api.purgeRecord(deviceA, purged, APPLIED_EVERY_ROW)

        // The tombstone the purge leaves behind is a row that costs nothing
        // and is counted as nothing: the count is over versions carrying
        // content, so what is left is the one record that was not purged.
        val storage = storageOf(deviceA)
        assertThat(storage["snapshots"]["count"].asLong()).isEqualTo(1)
        assertThat(storage["snapshots"]["bytes"].asLong())
            .isEqualTo(shortPayload.length.toLong())
        assertThat(storage["total_bytes"].asLong())
            .isEqualTo(shortPayload.length.toLong())
    }

    @Test
    fun `an account is told its own figures and never another's`() {
        push(deviceA, shortPayload)
        val stranger = api.enrolNewAccount("device-x")
        push(stranger, longPayload)
        val strangerBlob = ciphertext("an attachment on the other account")
        api.uploadBlob(stranger, sha256(strangerBlob), strangerBlob)

        // The two accounts hold payloads of different sizes on purpose. A
        // leak that merely crossed the boundary would show up as a wrong
        // number here, not only as a wrong count.
        assertThat(storageOf(deviceA)["total_bytes"].asLong())
            .isEqualTo(shortPayload.length.toLong())
        assertThat(storageOf(stranger)["total_bytes"].asLong())
            .isEqualTo(longPayload.length + strangerBlob.size.toLong())
        assertThat(storageOf(deviceA)["blobs"]["count"].asLong()).isZero()
    }

    @Test
    fun `an anonymous caller is told nothing about any account`() {
        push(deviceA, shortPayload)

        val anonymous = api.getJson("/account/storage")

        assertThat(anonymous.response.status)
            .isEqualTo(HttpStatus.UNAUTHORIZED.value())
    }

    private fun storageOf(token: String): JsonNode =
        api.readJson(api.accountStorage(token))

    /**
     * Two payloads of different, known lengths.
     *
     * Their character count is their byte count because the envelope is
     * base64url inside JSON and so is ASCII (`doc/encryption.md`) -- the
     * column measures octets, and these are the shape of the thing it
     * measures.
     */
    private val shortPayload = "one"
    private val longPayload = "a considerably longer payload"

    /** Pushes one version of a fresh record, and names it. */
    private fun push(token: String, contentJson: String): String {
        val recordId = UUID.randomUUID().toString()
        api.push(
            token,
            """
            {"snapshots":[{"client_change_id":"${UUID.randomUUID()}",
              "record_id":"$recordId","content_json":"$contentJson",
              "kind":"delta"}]}
            """.trimIndent(),
        )
        return recordId
    }

    /** Stand-in for a sealed attachment; the server never looks inside. */
    private fun ciphertext(marker: String) = marker.toByteArray()

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString(separator = "") { "%02x".format(it) }
}
