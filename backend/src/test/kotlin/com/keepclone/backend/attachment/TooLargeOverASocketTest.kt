package com.keepclone.backend.attachment

import com.keepclone.backend.server.API_VERSION
import com.keepclone.backend.server.API_VERSION_HEADER
import com.keepclone.backend.support.ApiTestClient
import com.keepclone.backend.support.PostgresTest
import org.apache.coyote.http11.AbstractHttp11Protocol
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.Timeout
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.test.context.SpringBootTest.WebEnvironment
import org.springframework.boot.tomcat.TomcatWebServer
import org.springframework.boot.web.server.context.WebServerApplicationContext
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.context.ApplicationContext
import org.springframework.context.annotation.Import
import org.springframework.http.HttpStatus
import org.springframework.test.context.TestPropertySource
import org.springframework.test.web.servlet.MockMvc
import tools.jackson.databind.ObjectMapper
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket
import java.util.concurrent.TimeUnit

/**
 * An upload refused as too large, answered on a real socket to a client that
 * sends the whole body before it reads a byte of the answer.
 *
 * MockMvc never runs Tomcat, so it cannot see what becomes of a body the
 * server declined to read: Tomcat reads and throws away up to
 * `server.tomcat.max-swallow-size` of it and closes the connection past that,
 * and a client still sending then gets a reset instead of the 413. A client
 * that reads while it sends may catch the 413 before the reset and pass
 * either way, so this one does not.
 *
 * Every body here is refused before it is hashed, so its bytes are filler.
 * What counts is how much of it is left unread when the server answers: more
 * than a swallow sized to the shipped cap, 11MB, would clear. This class runs
 * that 10MB cap, standing for a cap lowered after a larger picture was sealed
 * under a higher one.
 */
@SpringBootTest(webEnvironment = WebEnvironment.RANDOM_PORT)
@AutoConfigureMockMvc
@Import(PostgresTest::class)
@Timeout(value = 2, unit = TimeUnit.MINUTES)
class TooLargeOverASocketTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    context: ApplicationContext,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private val server = tomcatOf(context)
    private val client = SendThenReadClient(server.port, objectMapper)

    @Test
    fun `a picture far over a lowered cap is answered too large`() {
        val answer = client.upload(
            api.enrolNewAccount(),
            length = FAR_PAST_ELEVEN_MEGABYTES,
            declared = true,
        )

        assertTooLarge(answer)
    }

    @Test
    fun `a chunked body far past the cap is answered too large`() {
        val answer = client.upload(
            api.enrolNewAccount(),
            length = FAR_PAST_ELEVEN_MEGABYTES,
            declared = false,
        )

        assertTooLarge(answer)
    }

    @Test
    fun `a refused body is read to the highest cap, never unbounded`() {
        val protocol =
            server.tomcat.connector.protocolHandler as AbstractHttp11Protocol<*>

        val swallowed = protocol.maxSwallowSize.toLong()

        // The highest cap bounds every picture any cap ever let a device
        // seal, so no lower figure clears a picture sealed before a cap came
        // down. Tomcat reads a negative figure as no bound at all, so this
        // refuses an unlimited swallow too.
        assertThat(swallowed).isGreaterThanOrEqualTo(
            AttachmentProperties.HIGHEST_MAX_BLOB_SIZE.toBytes(),
        )
    }
}

/**
 * The same refusal with the cap raised past 11MB: an operator's choice, and
 * one that sets nothing else to keep the 413 reaching the phone.
 */
@SpringBootTest(webEnvironment = WebEnvironment.RANDOM_PORT)
@AutoConfigureMockMvc
@Import(PostgresTest::class)
@TestPropertySource(properties = ["keepclone.attachment.max-blob-size=12MB"])
@Timeout(value = 2, unit = TimeUnit.MINUTES)
class TooLargeAtARaisedCapTest @Autowired constructor(
    mockMvc: MockMvc,
    objectMapper: ObjectMapper,
    context: ApplicationContext,
) {

    private val api = ApiTestClient(mockMvc, objectMapper)
    private val client =
        SendThenReadClient(tomcatOf(context).port, objectMapper)

    @Test
    fun `an upload declared over a raised cap is answered too large`() {
        val answer = client.upload(
            api.enrolNewAccount(),
            length = FAR_PAST_ELEVEN_MEGABYTES,
            declared = true,
        )

        assertTooLarge(answer)
    }
}

/**
 * Far enough past 11MB, at either cap, that the sockets' buffers cannot take
 * in what is left once Tomcat stops reading. On a loopback they take in
 * close to 10MB between them, so a body less than that past the swallow
 * size fits: the client finishes sending, reads the 413 and passes whatever
 * the swallow size is. A chunked body at the 10MB cap leaves 38MB unread
 * here, 27MB past 11MB.
 */
private const val FAR_PAST_ELEVEN_MEGABYTES = 48L * 1024 * 1024

private fun tomcatOf(context: ApplicationContext) =
    (context as WebServerApplicationContext).webServer as TomcatWebServer

/**
 * The answer the phone needs: its sync marks the picture too large for good
 * only on a 413 naming this code, and goes on to the next picture.
 */
private fun assertTooLarge(answer: RawAnswer) {
    assertThat(answer.status).isEqualTo(HttpStatus.PAYLOAD_TOO_LARGE.value())
    assertThat(answer.error).isEqualTo("blob_too_large")
}

/** A status and the `error` its JSON body names, if it names one. */
private data class RawAnswer(val status: Int, val error: String?)

/**
 * Speaks just enough HTTP/1.1 to send a whole upload before it reads a byte
 * of the answer, which is the strictest order a client can keep.
 *
 * A hand-written client and not a library one: what a library does while it
 * sends -- read early, stop at the first answer -- is exactly what this has
 * to rule out.
 */
private class SendThenReadClient(
    private val port: Int,
    private val objectMapper: ObjectMapper,
) {

    /**
     * Uploads [length] bytes of filler, with a `Content-Length` when
     * [declared] and as a chunked body with none when not.
     */
    fun upload(token: String, length: Long, declared: Boolean): RawAnswer =
        Socket("localhost", port).use { socket ->
            socket.soTimeout = READ_TIMEOUT_MILLIS
            val out = BufferedOutputStream(socket.getOutputStream())
            out.write(ascii(head(token, length, declared)))
            when {
                declared -> writeFiller(out, length)
                else -> writeChunked(out, length)
            }
            out.flush()
            readAnswer(BufferedInputStream(socket.getInputStream()))
        }

    private fun head(token: String, length: Long, declared: Boolean): String {
        val framing = when {
            declared -> "Content-Length: $length"
            else -> "Transfer-Encoding: chunked"
        }
        return listOf(
            "PUT /attachment/blobs/${"0".repeat(64)} HTTP/1.1",
            "Host: localhost:$port",
            "Authorization: Bearer $token",
            "$API_VERSION_HEADER: $API_VERSION",
            "Content-Type: application/octet-stream",
            framing,
        ).joinToString(separator = "\r\n", postfix = "\r\n\r\n")
    }

    private fun writeFiller(out: OutputStream, length: Long) {
        var left = length
        while (left > 0) {
            val size = minOf(left, FILLER.size.toLong()).toInt()
            out.write(FILLER, 0, size)
            left -= size
        }
    }

    private fun writeChunked(out: OutputStream, length: Long) {
        var left = length
        while (left > 0) {
            val size = minOf(left, FILLER.size.toLong()).toInt()
            out.write(ascii("${size.toString(16)}\r\n"))
            out.write(FILLER, 0, size)
            out.write(ascii("\r\n"))
            left -= size
        }
        out.write(ascii("0\r\n\r\n"))
    }

    private fun readAnswer(input: InputStream): RawAnswer {
        val statusLine = readLine(input)
        val headers = generateSequence { readLine(input) }
            .takeWhile { it.isNotEmpty() }
            .associate { line ->
                line.substringBefore(':').lowercase() to
                    line.substringAfter(':').trim()
            }
        val body = readBody(input, headers)
        val status = statusLine.split(' ')[1].toInt()
        return RawAnswer(status, errorIn(body))
    }

    private fun readBody(input: InputStream, headers: Map<String, String>) =
        when {
            headers["transfer-encoding"] == "chunked" -> readChunks(input)
            "content-length" in headers ->
                input.readNBytes(headers.getValue("content-length").toInt())
            else -> input.readAllBytes()
        }

    private fun readChunks(input: InputStream): ByteArray {
        val body = ByteArrayOutputStream()
        while (true) {
            val size = readLine(input).substringBefore(';').trim().toInt(16)
            if (size == 0) return body.toByteArray()
            body.write(input.readNBytes(size))
            readLine(input)
        }
    }

    private fun errorIn(body: ByteArray): String? =
        if (body.isEmpty()) null
        else objectMapper.readTree(body)["error"]?.asString()

    /** One line of the head, without its CRLF; reads byte by byte. */
    private fun readLine(input: InputStream): String {
        val line = ByteArrayOutputStream()
        while (true) {
            val byte = input.read()
            check(byte != -1) { "the connection closed mid-answer" }
            if (byte == '\n'.code) {
                return line.toString(Charsets.US_ASCII).trimEnd('\r')
            }
            line.write(byte)
        }
    }

    private fun ascii(text: String) = text.toByteArray(Charsets.US_ASCII)

    private companion object {
        const val READ_TIMEOUT_MILLIS = 60_000
        val FILLER = ByteArray(64 * 1024) { it.toByte() }
    }
}
