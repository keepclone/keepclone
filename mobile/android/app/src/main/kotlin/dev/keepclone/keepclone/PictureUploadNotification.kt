package dev.keepclone.keepclone

import android.annotation.SuppressLint
import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * The two notices about picture uploads, each on a channel of its own
 * so the person can silence one without the other.
 *
 * - **Running**, while the job or the service sends: "Uploading N
 *   pictures" with a progress bar over their bytes; silent, low
 *   importance, gone when the sending ends. Its words are here, not in
 *   Dart: Dart may be gone while it runs.
 * - **Failure**, when an answer taken while the app is away left
 *   something only the person can fix. Its words are the sync screen's,
 *   handed from Dart (`lib/sync/picture_uploads.dart`); one notice,
 *   replaced, never stacked.
 *
 * A tap on either opens the app. No permission is asked for: without
 * it Android shows the running job in its task manager only (F155 V10).
 */
object PictureUploadNotification {
    const val RUNNING_ID = 0x7001
    private const val FAILURE_ID = 0x7002
    private const val RUNNING_CHANNEL = "picture_uploads"
    private const val FAILURE_CHANNEL = "picture_upload_problems"
    private const val TAG = "keepclone"

    /** Creates both channels; creating one that exists changes nothing. */
    fun channels(context: Context) {
        val manager = NotificationManagerCompat.from(context)
        manager.createNotificationChannel(
            NotificationChannelCompat.Builder(
                RUNNING_CHANNEL,
                NotificationManagerCompat.IMPORTANCE_LOW,
            ).setName(context.getString(R.string.picture_uploads_channel))
                .build(),
        )
        manager.createNotificationChannel(
            NotificationChannelCompat.Builder(
                FAILURE_CHANNEL,
                NotificationManagerCompat.IMPORTANCE_DEFAULT,
            ).setName(
                context.getString(R.string.picture_upload_problems_channel),
            ).build(),
        )
    }

    fun running(
        context: Context,
        progress: PictureUploads.Progress,
    ): Notification {
        val held = progress.held.coerceAtLeast(1)
        val title = context.resources.getQuantityString(
            R.plurals.picture_uploads_running,
            held,
            held,
        )
        return NotificationCompat.Builder(context, RUNNING_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle(title)
            .setProgress(100, progress.percent, progress.total <= 0)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setContentIntent(opening(context))
            .build()
    }

    /** The running notice redrawn, for the service, which owns its id. */
    @SuppressLint("MissingPermission")
    fun update(context: Context, progress: PictureUploads.Progress) {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return
        manager.notify(RUNNING_ID, running(context, progress))
    }

    /** Shows [words], replacing any failure notice shown before. */
    @SuppressLint("MissingPermission")
    fun showFailure(context: Context, words: String) {
        channels(context)
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) {
            Log.i(TAG, "picture upload notice not shown: notifications off")
            return
        }
        val notice = NotificationCompat.Builder(context, FAILURE_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_error)
            .setContentText(words)
            .setStyle(NotificationCompat.BigTextStyle().bigText(words))
            .setAutoCancel(true)
            .setContentIntent(opening(context))
            .build()
        manager.notify(FAILURE_ID, notice)
    }

    private fun opening(context: Context): PendingIntent {
        val open = Intent(context, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return PendingIntent.getActivity(
            context,
            0,
            open,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }
}
