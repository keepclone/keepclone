package dev.keepclone.keepclone

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Answers `share` in `lib/log/log_share.dart`: opens Android's share
 * sheet on the text file the Dart side wrote into the app's cache.
 *
 * The file goes out as a `content://` link from this app's
 * `FileProvider`, readable by the target the person picks and by no
 * other app, and only for as long as that target holds the intent.
 *
 * Nothing here logs the file's contents or its path.
 */
class LogShare(
    private val activity: Activity,
) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (call.method != SHARE) {
            result.notImplemented()
            return
        }
        val path = call.argument<String>(PATH)
        if (path == null) {
            result.error("no_path", "the share named no file", null)
            return
        }
        try {
            share(File(path))
        } catch (error: RuntimeException) {
            result.error("refused", error.javaClass.name, null)
            return
        }
        result.success(null)
    }

    /**
     * Throws `IllegalArgumentException` for a file outside the folder
     * `res/xml/log_share_paths.xml` names.
     */
    private fun share(file: File) {
        val link = FileProvider.getUriForFile(activity, AUTHORITY, file)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_STREAM, link)
            putExtra(Intent.EXTRA_SUBJECT, SUBJECT)
            // The share sheet's own preview is granted the link only
            // through ClipData; EXTRA_STREAM alone grants the target and
            // leaves the sheet refused it.
            clipData = ClipData.newRawUri(SUBJECT, link)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(send, null)
        activity.startActivity(chooser)
    }

    companion object {
        private const val CHANNEL = "keepclone/log_share"
        private const val SHARE = "share"
        private const val PATH = "path"

        /** The manifest's `<provider>` authority. */
        private const val AUTHORITY = "dev.keepclone.keepclone.logshare"

        /** What a mail app puts in the subject line. */
        private const val SUBJECT = "keepclone app log"

        fun register(messenger: BinaryMessenger, activity: Activity) {
            MethodChannel(messenger, CHANNEL)
                .setMethodCallHandler(LogShare(activity))
        }
    }
}
