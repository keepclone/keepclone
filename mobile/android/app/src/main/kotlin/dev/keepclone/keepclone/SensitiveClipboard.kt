package dev.keepclone.keepclone

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.PersistableBundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Answers `copySensitive` in `lib/auth/sensitive_clipboard.dart`: puts
 * the text on the clipboard with Android's sensitive mark, which
 * Flutter's own clipboard call never sets.
 *
 * Nothing here logs, and no error carries the text: it is a secret.
 */
class SensitiveClipboard(
    private val context: Context,
) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (call.method != COPY) {
            result.notImplemented()
            return
        }
        val text = call.argument<String>(TEXT)
        if (text == null) {
            result.error("no_text", "the copy carried no text", null)
            return
        }
        try {
            copy(text)
        } catch (error: RuntimeException) {
            // The type only: a message could quote the clip.
            result.error("refused", error.javaClass.name, null)
            return
        }
        result.success(null)
    }

    private fun copy(text: String) {
        val clip = ClipData.newPlainText(LABEL, text)
        // The key, not ClipDescription.EXTRA_IS_SENSITIVE: the constant
        // is API 33, and Android's guidance is to set the mark on every
        // version, where a keyboard may read it all the same.
        clip.description.extras = PersistableBundle().apply {
            putBoolean(IS_SENSITIVE, true)
        }
        val clipboard = checkNotNull(
            context.getSystemService(ClipboardManager::class.java),
        )
        clipboard.setPrimaryClip(clip)
    }

    companion object {
        private const val CHANNEL = "keepclone/sensitive_clipboard"
        private const val COPY = "copy"
        private const val TEXT = "text"
        private const val IS_SENSITIVE =
            "android.content.extra.IS_SENSITIVE"

        /**
         * Some clipboard screens show the label even where they hide the
         * text, so it is a fixed word that carries nothing of the clip.
         */
        private const val LABEL = "Recovery kit"

        fun register(messenger: BinaryMessenger, context: Context) {
            MethodChannel(messenger, CHANNEL)
                .setMethodCallHandler(SensitiveClipboard(context))
        }
    }
}
