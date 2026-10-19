package dev.keepclone.keepclone

import android.app.job.JobParameters
import android.app.job.JobService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.RequiresApi
import kotlin.concurrent.thread

/**
 * Keeps the process and its network while picture uploads are sent,
 * after the person has left the app: a user-initiated data transfer job,
 * Android 14 and later (RFC011 d). Android has no time cap on it, and
 * shows its notice for as long as it runs.
 *
 * It decides nothing about an answer and retries nothing: a stop
 * answers the send in flight by its phase and returns `false`, so
 * Android does not run it again; the core sends again at its next
 * hand-out (ADR-0021).
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class PictureUploadJob : JobService() {
    private val main = Handler(Looper.getMainLooper())
    private var run: PictureUploads.Run? = null
    private var shown: PictureUploads.Progress? = null

    /**
     * Started with nothing held and no attach's order expected, the job
     * ends at once and posts nothing: that is Android starting it again
     * in a new process after a kill, whose queue died with the old one.
     * F158 replaces this with the start of the core without a screen.
     * Started for an expected order ([PictureUploads.expect]), it waits
     * a bounded time for it.
     */
    override fun onStartJob(params: JobParameters): Boolean =
        when (val begun = PictureUploads.begin()) {
            PictureUploads.Begun.NothingHeld -> {
                Log.i(TAG, "picture upload job started with nothing held")
                false
            }
            PictureUploads.Begun.Busy -> false
            is PictureUploads.Begun.Started -> {
                started(begun.run, params)
                true
            }
        }

    override fun onStopJob(params: JobParameters): Boolean {
        main.removeCallbacksAndMessages(null)
        Log.i(TAG, "picture upload job stopped: ${params.stopReason}")
        PictureUploads.stop(run)
        return false
    }

    private fun started(run: PictureUploads.Run, params: JobParameters) {
        this.run = run
        thread(name = "picture-uploads") {
            PictureUploads.send(run, params.network) {
                main.removeCallbacksAndMessages(null)
                jobFinished(params, false)
            }
        }
        main.postDelayed({ notice(run, params) }, NOTICE_DELAY_MILLIS)
    }

    /**
     * The running notice, then once a second while it changes. Android
     * stops a user-initiated job that has none ten seconds after it
     * started; the short wait keeps a send that ends at once — a fast
     * link, a server that refuses — from showing one at all.
     */
    private fun notice(run: PictureUploads.Run, params: JobParameters) {
        if (!PictureUploads.isRunning(run)) return
        val progress = PictureUploads.progress()
        if (progress.changedFrom(shown)) {
            setNotification(
                params,
                PictureUploadNotification.RUNNING_ID,
                PictureUploadNotification.running(this, progress),
                JOB_END_NOTIFICATION_POLICY_REMOVE,
            )
            shown = progress
        }
        main.postDelayed({ notice(run, params) }, NOTICE_EVERY_MILLIS)
    }

    private companion object {
        const val TAG = "keepclone"
        const val NOTICE_DELAY_MILLIS = 2_000L
        const val NOTICE_EVERY_MILLIS = 1_000L
    }
}
