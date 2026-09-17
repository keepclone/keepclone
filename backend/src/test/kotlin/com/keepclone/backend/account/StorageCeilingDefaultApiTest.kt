package com.keepclone.backend.account

import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.annotation.Import
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper
import java.time.Duration
import java.util.UUID

/**
 * A deployment that bounds every account by default, which is what a hosted
 * one does before any plan raises a particular account's limit
 * (`doc/adr/0035-an-accounts-storage-is-bounded.md`).
 *
 * The default is tiny so that a payload a few bytes long crosses it; what
 * is under test is which limit applies, not how large one is.
 */
@SpringBootTest(properties = ["keepclone.account.storage.default-bytes=64B"])
@AutoConfigureMockMvc
@Import(PostgresTest::class)
class StorageCeilingDefaultApiTest @Autowired constructor(
    mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
    private val jdbc: JdbcClient,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private lateinit var accountId: UUID
    private lateinit var device: String

    @BeforeEach
    fun setUp() {
        val created = api.readJson(api.createAccount())
        accountId = UUID.fromString(created["account_id"].asString())
        device = api.enrol(created["api_key"].asString(), "device-a")
    }

    @Test
    fun `an account nothing has bounded is held to the deployment default`() {
        val refused = push(payload(65))
        val stored = push(payload(64))

        assertThat(reasonsIn(refused)).containsExactly("account_full")
        assertThat(stored["rejected"]).isEmpty()
        val storage = storage()
        assertThat(storage["limit_bytes"].asLong()).isEqualTo(64)
        // The default has no end, so there is nothing to say about one.
        assertThat(storage.has("limit_until")).isFalse()
    }

    @Test
    fun `an account whose own limit has lapsed falls back to the deployment default`() {
        limitTo(1000, lapsingIn = Duration.ofDays(-1))

        val ack = push(payload(65))

        assertThat(reasonsIn(ack)).containsExactly("account_full")
        val storage = storage()
        assertThat(storage["limit_bytes"].asLong()).isEqualTo(64)
        assertThat(storage.has("limit_until")).isFalse()
    }

    @Test
    fun `an account's own limit outranks the default while it holds`() {
        limitTo(1000, lapsingIn = Duration.ofDays(30))

        val ack = push(payload(65))

        assertThat(ack["rejected"]).isEmpty()
        val storage = storage()
        assertThat(storage["limit_bytes"].asLong()).isEqualTo(1000)
        assertThat(storage.has("limit_until")).isTrue()
    }

    /** As `StorageCeilingApiTest` writes one: by hand, onto the row. */
    private fun limitTo(bytes: Long, lapsingIn: Duration) {
        jdbc.sql(
            """
            update accounts
            set storage_limit_bytes = :bytes,
                storage_limit_until = now() + make_interval(secs => :secs)
            where id = :accountId
            """.trimIndent(),
        )
            .param("bytes", bytes)
            .param("secs", lapsingIn.toSeconds())
            .param("accountId", accountId)
            .update()
    }

    private fun storage(): JsonNode = api.readJson(api.accountStorage(device))

    private fun payload(length: Int) = "x".repeat(length)

    private fun push(contentJson: String): JsonNode {
        val snapshot = mapOf(
            "client_change_id" to UUID.randomUUID().toString(),
            "record_id" to UUID.randomUUID().toString(),
            "content_json" to contentJson,
            "kind" to "delta",
        )
        val body = mapOf("snapshots" to listOf(snapshot))
        return api.readJson(
            api.push(device, objectMapper.writeValueAsString(body)),
        )
    }

    private fun reasonsIn(ack: JsonNode): List<String> =
        ack["rejected"].values().map { it["reason"].asString() }
}
