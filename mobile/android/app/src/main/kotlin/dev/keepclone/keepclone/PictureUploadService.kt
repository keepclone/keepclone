package dev.keepclone.keepclone

import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.ServiceCompat
import kotlin.concurrent.thread

/**
 * [PictureUploadJob] below Android 14, which has no user-initiated
 * jobs: a data-sync foreground service that keeps the process and its
 * network while the queue is sent, with the same notice.
 *
 * `START_NOT_STICKY`: a service the system kills is not started again.
 * Nothing would be in its queue, and the core hands every owed picture
 * out at the next open (F158 decides any restart).
 */
class PictureUploadService : Service() {
    private val main = Handler(Looper.getMainLooper())

    /**
     * A loop and the latest start it answered. Its end stops the service
     * with that start's id, which does nothing once a later start began
     * another loop (`stopSelf(int)`).
     */
    private class Loop(val run: PictureUploads.Run, var latestStart: Int)

    private var loop: Loop? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int,
    ): Int {
        foreground()
        when (val begun = PictureUploads.begin()) {
            PictureUploads.Begun.NothingHeld -> stopSelf(startId)
            PictureUploads.Begun.Busy -> loop?.latestStart = startId
            is PictureUploads.Begun.Started ->
                started(Loop(begun.run, startId).also { loop = it })
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private fun started(loop: Loop) {
        thread(name = "picture-uploads") {
            PictureUploads.send(loop.run, null) {
                stopSelf(loop.latestStart)
            }
        }
        main.postDelayed({ notice(loop.run) }, NOTICE_EVERY_MILLIS)
    }

    /**
     * Android requires a foreground service's notice within seconds of
     * its start, so it is posted at once; from Android 12 the system
     * itself holds it back for ten seconds.
     */
    private fun foreground() {
        val type =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            } else {
                0
            }
        ServiceCompat.startForeground(
            this,
            PictureUploadNotification.RUNNING_ID,
            PictureUploadNotification.running(this, PictureUploads.progress()),
            type,
        )
    }

    private fun notice(run: PictureUploads.Run) {
        if (!PictureUploads.isRunning(run)) return
        PictureUploadNotification.update(this, PictureUploads.progress())
        main.postDelayed({ notice(run) }, NOTICE_EVERY_MILLIS)
    }

    private companion object {
        const val NOTICE_EVERY_MILLIS = 1_000L
    }
}
