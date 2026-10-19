package dev.keepclone.keepclone

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Answers `lib/sync/picture_upload_channel.dart`: hands orders to
 * [PictureUploads], and each answer back to Dart unread.
 *
 * Registered per Flutter engine and let go with it, while the queue
 * lives for the process: an answer that comes while no engine listens
 * waits there for the next engine's report.
 *
 * An order's `Authorization` arrives here in memory and goes nowhere
 * but the request: no log line, error or `toString` carries it.
 */
class PictureUploadChannel private constructor(
    private val context: Context,
    private val channel: MethodChannel,
) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            if (!answered(call, result)) result.notImplemented()
        } catch (refused: RuntimeException) {
            // The type only: a message could quote an order's field.
            result.error("refused", refused.javaClass.name, null)
        }
    }

    /** Answers [call]; false for a method this channel has not. */
    private fun answered(
        call: MethodCall,
        result: MethodChannel.Result,
    ): Boolean {
        when (call.method) {
            "outgoingDirectory" -> result.success(outgoing().absolutePath)
            "held" -> result.success(held())
            "expect" -> PictureUploads.expect(context)
            "handOut" -> PictureUploads.handOut(context, orders(call))
            "cancel" -> PictureUploads.cancel(call.argument("addresses"))
            "taken" -> PictureUploads.taken(call.argument("address")!!)
            "showFailure" -> PictureUploadNotification.showFailure(
                context,
                call.argument("words")!!,
            )
            else -> return false
        }
        if (call.method !in ANSWERING) result.success(null)
        return true
    }

    private fun held() = PictureUploads.held().map { (address, answer) ->
        mapOf("address" to address, "answer" to answer?.onTheChannel())
    }

    /**
     * Where the core writes each order's file copy: under
     * `noBackupFilesDir`, which Android never backs up or moves to
     * another device, so no backup rule has to be kept right.
     */
    private fun outgoing() = File(context.noBackupFilesDir, OUTGOING)

    private fun orders(call: MethodCall): List<PictureUploadOrder> =
        call.argument<List<Map<String, Any?>>>("orders")!!.map(::order)

    private fun order(fields: Map<String, Any?>) = PictureUploadOrder(
        address = fields["address"] as String,
        url = fields["url"] as String,
        headers = (fields["headers"] as List<*>).map {
            val header = it as Map<*, *>
            header["name"] as String to header["value"] as String
        },
        authorization = fields["authorization"] as String,
        filePath = fields["filePath"] as String,
        length = (fields["length"] as Number).toLong(),
        connectMillis = (fields["connectMillis"] as Number).toLong(),
        headersMillis = (fields["headersMillis"] as Number).toLong(),
        bodyMillis = (fields["bodyMillis"] as Number).toLong(),
    )

    /** Each answer to Dart, on the main thread, while this engine lives. */
    private val listener: (String, PictureUploadAnswer) -> Unit =
        { address, answer ->
            channel.invokeMethod(
                "answered",
                mapOf("address" to address, "answer" to answer.onTheChannel()),
            )
        }

    /** For `cleanUpFlutterEngine`: answers wait in the queue from now. */
    fun release() {
        PictureUploads.forget(listener)
        channel.setMethodCallHandler(null)
    }

    companion object {
        private const val CHANNEL = "keepclone/picture_uploads"
        private const val OUTGOING = "outgoing"

        /** The methods that answer a value; every other answers null. */
        private val ANSWERING = setOf("outgoingDirectory", "held")

        fun register(
            messenger: BinaryMessenger,
            context: Context,
        ): PictureUploadChannel {
            val channel = MethodChannel(messenger, CHANNEL)
            return PictureUploadChannel(context, channel).also {
                channel.setMethodCallHandler(it)
                PictureUploads.listen(it.listener)
            }
        }
    }
}
