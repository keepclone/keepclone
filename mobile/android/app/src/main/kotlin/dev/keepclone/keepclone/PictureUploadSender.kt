package dev.keepclone.keepclone

import android.net.Network
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * One picture upload, as the core built it (F156's order): the PUT, its
 * headers, the body in a file, the bounds of each phase. Held in memory
 * only; nothing here is written anywhere (RFC029 c, ADR-0008).
 */
class PictureUploadOrder(
    val address: String,
    val url: String,
    val headers: List<Pair<String, String>>,
    val authorization: String,
    val filePath: String,
    val length: Long,
    val connectMillis: Long,
    val headersMillis: Long,
    val bodyMillis: Long,
) {
    /** The address alone: a header or the token must never print. */
    override fun toString() = "PictureUploadOrder($address)"
}

/**
 * What came back for one order, unread: a status and at most 64 KiB of
 * its body, or which kind of no answer. Which answer means what is the
 * core's; nothing on this side reads one.
 */
sealed class PictureUploadAnswer {
    class Response(val status: Int, val body: ByteArray) :
        PictureUploadAnswer()

    /** Nothing reached the server. */
    object NotConnected : PictureUploadAnswer()

    /** A connection was made and no status came back. */
    object BeforeHeaders : PictureUploadAnswer()

    /** The status came and the body did not, whole. */
    object AfterHeaders : PictureUploadAnswer()

    /** As `lib/sync/picture_upload_channel.dart` reads it. */
    fun onTheChannel(): Map<String, Any> = when (this) {
        is Response -> mapOf(
            "kind" to "response",
            "status" to status,
            "body" to body,
        )
        NotConnected -> mapOf("kind" to "notConnected")
        BeforeHeaders -> mapOf("kind" to "beforeHeaders")
        AfterHeaders -> mapOf("kind" to "afterHeaders")
    }
}

/**
 * Sends one order with the platform's own HTTP stack, over the network
 * the job was given.
 *
 * Plain `http://` and a CA from the phone's user store are allowed by
 * `res/xml/network_security_config.xml`, so this reaches what the
 * core's own client reaches; which address may be used at all is the
 * core's rule (ADR-0042, ADR-0044, RFC028). The one decided exception
 * to "nothing in this tree opens a socket" (mobile/CLAUDE.md) is this
 * class, recorded in ADR-0042.
 *
 * **It follows no redirect** (RFC028): the order carries the device
 * token, and ADR-0044's redirect rule binds the core's client, not this
 * one. A 3xx is answered as the response it is. **It retries
 * nothing**: the core decides every retry.
 *
 * Each phase has its own bound, because `readTimeout` bounds a gap
 * between bytes and not a phase: a timer disconnects the request when
 * the phase runs past it, and the phase it was in is the answer.
 */
class PictureUploadSender(
    private val order: PictureUploadOrder,
    private val network: Network?,
    private val written: (Long) -> Unit,
) {
    private enum class Phase { CONNECTING, SENDING, READING }

    @Volatile private var phase = Phase.CONNECTING

    @Volatile private var connection: HttpURLConnection? = null

    @Volatile private var stopped = false

    /** Blocks until the order is answered; never throws. */
    fun send(): PictureUploadAnswer =
        try {
            FileInputStream(File(order.filePath)).use { body -> sent(body) }
        } catch (_: IOException) {
            answerFor(phase)
        } catch (_: RuntimeException) {
            // Android's stack throws some refusals unchecked (a policy,
            // a malformed address); the phase still says what came.
            answerFor(phase)
        } finally {
            connection?.disconnect()
        }

    /**
     * Ends the send from another thread: [send] returns what the phase
     * it was in means.
     */
    fun stop() {
        stopped = true
        connection?.disconnect()
    }

    private fun sent(body: InputStream): PictureUploadAnswer {
        val opened = opened()
        connection = opened
        if (stopped) throw IOException("stopped before the send")
        bounded(order.connectMillis) { opened.connect() }
        phase = Phase.SENDING
        val status = bounded(order.headersMillis) {
            write(body, opened)
            opened.responseCode
        }
        if (status < 0) throw IOException("no status line")
        phase = Phase.READING
        val read = bounded(order.bodyMillis) { read(opened, status) }
        return PictureUploadAnswer.Response(status, read)
    }

    private fun opened(): HttpURLConnection {
        val url = URL(order.url)
        val connection = (network?.openConnection(url) ?: url.openConnection())
            as HttpURLConnection
        return connection.apply {
            requestMethod = "PUT"
            instanceFollowRedirects = false
            useCaches = false
            doOutput = true
            connectTimeout = order.connectMillis.toInt()
            readTimeout = order.headersMillis.toInt()
            setFixedLengthStreamingMode(order.length)
            order.headers.forEach { (name, value) ->
                addRequestProperty(name, value)
            }
            setRequestProperty("Authorization", order.authorization)
        }
    }

    private fun write(body: InputStream, connection: HttpURLConnection) {
        val buffer = ByteArray(CHUNK)
        var sent = 0L
        connection.outputStream.use { out ->
            while (true) {
                val count = body.read(buffer)
                if (count < 0) break
                out.write(buffer, 0, count)
                sent += count
                written(sent)
            }
        }
    }

    /** At most [BODY_LIMIT] bytes of the answer's body; no more is read. */
    private fun read(connection: HttpURLConnection, status: Int): ByteArray {
        val stream = if (status >= 400) {
            connection.errorStream
        } else {
            connection.inputStream
        }
        if (stream == null) return ByteArray(0)
        val kept = ByteArrayOutputStream()
        val buffer = ByteArray(CHUNK)
        stream.use {
            while (kept.size() < BODY_LIMIT) {
                val wanted = minOf(buffer.size, BODY_LIMIT - kept.size())
                val count = it.read(buffer, 0, wanted)
                if (count < 0) break
                kept.write(buffer, 0, count)
            }
        }
        return kept.toByteArray()
    }

    /** [step], with the connection cut once [millis] have passed. */
    private fun <T> bounded(millis: Long, step: () -> T): T {
        val cut: ScheduledFuture<*> = timers.schedule(
            { connection?.disconnect() },
            millis,
            TimeUnit.MILLISECONDS,
        )
        try {
            return step()
        } finally {
            cut.cancel(false)
        }
    }

    private fun answerFor(phase: Phase): PictureUploadAnswer = when (phase) {
        Phase.CONNECTING -> PictureUploadAnswer.NotConnected
        Phase.SENDING -> PictureUploadAnswer.BeforeHeaders
        Phase.READING -> PictureUploadAnswer.AfterHeaders
    }

    private companion object {
        const val CHUNK = 64 * 1024

        /** F156's cap on an answer's body. */
        const val BODY_LIMIT = 64 * 1024

        /** One daemon thread for every phase's cut. */
        val timers = Executors.newSingleThreadScheduledExecutor { task ->
            Thread(task, "picture-upload-bounds").apply { isDaemon = true }
        }
    }
}
