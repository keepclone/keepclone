package com.keepclone.backend.support

import com.keepclone.backend.server.API_VERSION
import com.keepclone.backend.server.API_VERSION_HEADER
import org.springframework.http.MediaType
import org.springframework.test.web.servlet.MockHttpServletRequestDsl
import org.springframework.test.web.servlet.MockMvc
import org.springframework.test.web.servlet.MvcResult
import org.springframework.test.web.servlet.delete
import org.springframework.test.web.servlet.get
import org.springframework.test.web.servlet.post
import org.springframework.test.web.servlet.put
import tools.jackson.databind.JsonNode
import tools.jackson.databind.ObjectMapper

/**
 * The `applied_seq` of a device that has applied every row there is: its
 * delete is never refused as `record_changed`.
 */
const val APPLIED_EVERY_ROW = Long.MAX_VALUE

/**
 * Drives the API the way the Flutter client does -- JSON in, JSON out, with
 * the API version declared on every call -- so tests exercise the real wire
 * contract, including its snake_case naming, rather than bypassing
 * serialization.
 */
class ApiTestClient(
    private val mockMvc: MockMvc,
    private val objectMapper: ObjectMapper,
    /**
     * The contract every call declares, or null for a client old enough to
     * predate the header.
     *
     * A parameter rather than a constant because the floor is only testable
     * from below: the tests that matter are the ones sending an old version
     * or none at all (`doc/adr/0029-api-version-negotiation.md` §2).
     */
    private val apiVersion: Int? = API_VERSION,
) {

    fun createAccount(): MvcResult = postJson("/accounts", emptyMap())

    /** A fresh account, an enrolled device, and the token it holds. */
    fun enrolNewAccount(deviceId: String = "device-a"): String =
        enrol(readJson(createAccount())["api_key"].asString(), deviceId)

    fun enrol(apiKey: String, deviceId: String): String =
        readJson(enrolResult(apiKey, deviceId))["token"].asString()

    fun enrolResult(apiKey: String, deviceId: String): MvcResult =
        postJson("/auth/enrol", mapOf("api_key" to apiKey, "device_id" to deviceId))

    fun serverInfo(): MvcResult =
        mockMvc.get("/server/info") { declareApiVersion() }.andReturn()

    fun listDevices(token: String): MvcResult = getJson("/auth/devices", token)

    fun revokeDevice(token: String, deviceRowId: String): MvcResult =
        mockMvc.delete("/auth/devices/{deviceRowId}", deviceRowId) {
            declareApiVersion()
            header("Authorization", "Bearer $token")
        }.andReturn()

    fun listKeys(token: String): MvcResult = getJson("/auth/keys", token)

    fun mintKey(token: String): MvcResult = postJson("/auth/keys", emptyMap(), token)

    fun revokeKey(token: String, keyId: String): MvcResult =
        mockMvc.delete("/auth/keys/{keyId}", keyId) {
            declareApiVersion()
            header("Authorization", "Bearer $token")
        }.andReturn()

    fun accountStorage(token: String): MvcResult =
        getJson("/account/storage", token)

    fun readKeyMaterial(token: String): MvcResult =
        getJson("/account/key-material", token)

    /** Adoption: the account's first key material. */
    fun createKeyMaterial(token: String, materialJson: String): MvcResult =
        postJson("/account/key-material", mapOf("material_json" to materialJson), token)

    /** The repair: key material a device still holds, put back. */
    fun restoreKeyMaterial(token: String, materialJson: String): MvcResult =
        postJson(
            "/account/key-material:restore",
            mapOf("material_json" to materialJson),
            token,
        )

    /** A rewrap: replaces material the account already has. */
    fun replaceKeyMaterial(token: String, materialJson: String): MvcResult =
        putJson("/account/key-material", mapOf("material_json" to materialJson), token)

    /** Sends no `Authorization` header at all when [token] is null. */
    fun getJson(path: String, token: String? = null): MvcResult =
        mockMvc.get(path) {
            declareApiVersion()
            token?.let { header("Authorization", "Bearer $it") }
        }.andReturn()

    fun push(token: String, body: String): MvcResult = postJson("/sync/push", body, token)

    fun pull(token: String, cursor: String? = null): MvcResult =
        postJson("/sync/pull", mapOf("cursor" to mapOf("value" to cursor)), token)

    /**
     * Deletes the record for good as a device that has applied its rows
     * through [appliedSeq]; [APPLIED_EVERY_ROW] for a test whose claim is not
     * about the refusal.
     */
    fun purgeRecord(
        token: String,
        recordId: String,
        appliedSeq: Long,
    ): MvcResult = purgeRecordNaming(token, recordId, appliedSeq.toString())

    /**
     * [purgeRecord] with `applied_seq` as the text a client sent, and none at
     * all for null: what a test of a malformed one needs.
     */
    fun purgeRecordNaming(
        token: String,
        recordId: String,
        appliedSeq: String?,
    ): MvcResult =
        mockMvc.delete("/sync/records/{recordId}", recordId) {
            declareApiVersion()
            appliedSeq?.let { param("applied_seq", it) }
            header("Authorization", "Bearer $token")
        }.andReturn()

    fun fetchRecords(token: String, recordIds: List<String>): MvcResult =
        postJson("/sync/records:fetch", mapOf("record_ids" to recordIds), token)

    fun purgeSnapshots(token: String, seqs: List<Long>): MvcResult =
        postJson("/sync/snapshots:purge", mapOf("seqs" to seqs), token)

    /**
     * Uploads a blob as a raw body, the way the client will.
     *
     * [declaredLength] overrides the `Content-Length` MockMvc computes, so a
     * test can send a body that lies about its own size -- which is the case
     * the size cap has to survive without help from the header.
     */
    fun uploadBlob(
        token: String,
        ciphertextHash: String,
        bytes: ByteArray,
        declaredLength: Long? = null,
    ): MvcResult = mockMvc.put(
        "/attachment/blobs/{ciphertextHash}",
        ciphertextHash,
    ) {
        declareApiVersion()
        contentType = MediaType.APPLICATION_OCTET_STREAM
        content = bytes
        declaredLength?.let { header("Content-Length", it) }
        header("Authorization", "Bearer $token")
    }.andReturn()

    fun downloadBlob(token: String, ciphertextHash: String): MvcResult =
        mockMvc.get("/attachment/blobs/{ciphertextHash}", ciphertextHash) {
            declareApiVersion()
            header("Authorization", "Bearer $token")
        }.andReturn()

    fun deleteBlob(token: String, ciphertextHash: String): MvcResult =
        mockMvc.delete("/attachment/blobs/{ciphertextHash}", ciphertextHash) {
            declareApiVersion()
            header("Authorization", "Bearer $token")
        }.andReturn()

    fun putJson(path: String, body: Map<String, Any?>, token: String? = null): MvcResult =
        mockMvc.put(path) {
            declareApiVersion()
            contentType = MediaType.APPLICATION_JSON
            content = objectMapper.writeValueAsString(body)
            token?.let { header("Authorization", "Bearer $it") }
        }.andReturn()

    fun postJson(path: String, body: Map<String, Any?>, token: String? = null): MvcResult =
        postJson(path, objectMapper.writeValueAsString(body), token)

    fun postJson(path: String, body: String, token: String? = null): MvcResult =
        mockMvc.post(path) {
            declareApiVersion()
            contentType = MediaType.APPLICATION_JSON
            content = body
            token?.let { header("Authorization", "Bearer $it") }
        }.andReturn()

    fun readJson(result: MvcResult): JsonNode =
        objectMapper.readTree(result.response.contentAsString)

    /** Declares [apiVersion], as every real request does, unless it is null. */
    private fun MockHttpServletRequestDsl.declareApiVersion() {
        apiVersion?.let { header(API_VERSION_HEADER, it) }
    }
}
