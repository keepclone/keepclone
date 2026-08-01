package com.keepclone.backend.support

import org.springframework.http.MediaType
import org.springframework.test.web.servlet.MockMvc
import org.springframework.test.web.servlet.MvcResult
import org.springframework.test.web.servlet.delete
import org.springframework.test.web.servlet.post
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper

/**
 * Drives the API the way the Flutter client does -- JSON in, JSON out -- so
 * tests exercise the real wire contract, including its snake_case naming,
 * rather than bypassing serialization.
 */
class ApiTestClient(
    private val mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
) {

    fun register(email: String, password: String): MvcResult =
        postJson("/auth/register", mapOf("email" to email, "password" to password))

    fun login(
        email: String,
        password: String,
        deviceId: String,
        deviceName: String? = null,
    ): String {
        val body = buildMap {
            put("email", email)
            put("password", password)
            put("device_id", deviceId)
            deviceName?.let { put("device_name", it) }
        }
        return readJson(postJson("/auth/login", body))["token"].asString()
    }

    fun push(token: String, body: String): MvcResult = postJson("/sync/push", body, token)

    fun pull(token: String, cursor: String? = null): MvcResult =
        postJson("/sync/pull", mapOf("cursor" to mapOf("value" to cursor)), token)

    fun purgeRecord(token: String, recordId: String): MvcResult =
        mockMvc.delete("/sync/records/{recordId}", recordId) {
            header("Authorization", "Bearer $token")
        }.andReturn()

    fun fetchRecords(token: String, recordIds: List<String>): MvcResult =
        postJson("/sync/records:fetch", mapOf("record_ids" to recordIds), token)

    fun purgeSnapshots(token: String, seqs: List<Long>): MvcResult =
        postJson("/sync/snapshots:purge", mapOf("seqs" to seqs), token)

    fun postJson(path: String, body: Map<String, Any?>, token: String? = null): MvcResult =
        postJson(path, objectMapper.writeValueAsString(body), token)

    fun postJson(path: String, body: String, token: String? = null): MvcResult =
        mockMvc.post(path) {
            contentType = MediaType.APPLICATION_JSON
            content = body
            token?.let { header("Authorization", "Bearer $it") }
        }.andReturn()

    fun readJson(result: MvcResult): JsonNode =
        objectMapper.readTree(result.response.contentAsString)
}
