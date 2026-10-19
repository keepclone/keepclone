package dev.keepclone.keepclone

import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * The picture uploads this process holds: the orders the core handed
 * out, in order, and the answers not yet taken. **In memory only**: a
 * kill loses them, and the core hands every owed picture out again at
 * the next open (RFC029 c; the restart is F158's).
 *
 * One object for the process, not per Flutter engine: answers wait here
 * while no Dart listens, and the next engine's report carries them.
 *
 * It starts the job (Android 14 and later) or the foreground service
 * (below 14) that keeps the process and its network while it sends,
 * one order at a time. Neither retries: a stop answers the order and
 * the core decides (ADR-0021, F155 V7).
 */
object PictureUploads {
    /** One send loop, from the start Android gave it to its end. */
    class Run internal constructor(val id: Int) {
        /** Android stopped it ([stop]). */
        @Volatile var stopped = false
            internal set
    }

    /** What [begin] found. */
    sealed class Begun {
        class Started(val run: Run) : Begun()

        /** A loop already runs; it takes what joined the queue. */
        object Busy : Begun()

        /** Nothing to send: Android started us again after a kill. */
        object NothingHeld : Begun()
    }

    /** What the running notice shows. */
    class Progress(val held: Int, val sent: Long, val total: Long) {
        val percent: Int
            get() = if (total <= 0) 0 else (sent * 100 / total).toInt()

        /** Whether the notice would read differently from [shown]'s. */
        fun changedFrom(shown: Progress?) =
            shown == null || shown.held != held || shown.percent != percent
    }

    private val lock = ReentrantLock()
    private val changed = lock.newCondition()
    private val main = Handler(Looper.getMainLooper())

    private val queue = ArrayDeque<PictureUploadOrder>()
    private var sending: PictureUploadOrder? = null
    private var sender: PictureUploadSender? = null
    private val answers = LinkedHashMap<String, PictureUploadAnswer>()
    private var running: Run? = null
    private var runs = 0
    private var sentBefore = 0L

    /** Attaches Dart sent whose order has not come yet ([expect]). */
    private var expected = 0

    /** When the latest of those stops being waited for, in nanoTime. */
    private var expectedUntil = 0L

    /**
     * A job or service start Android accepted that has not begun yet:
     * an order that comes meanwhile joins the queue it will send, rather
     * than asking for a start again, which Android refuses once the app
     * has left the front.
     */
    private var startPending = false

    @Volatile private var sentOfCurrent = 0L

    /**
     * Called on the main thread with each answer while an engine's
     * channel listens; set and cleared on the main thread.
     */
    private var listener: ((String, PictureUploadAnswer) -> Unit)? = null

    fun listen(to: (String, PictureUploadAnswer) -> Unit) {
        listener = to
    }

    /** Stops [from] listening, unless a later engine's listener took over. */
    fun forget(from: (String, PictureUploadAnswer) -> Unit) {
        if (listener === from) listener = null
    }

    /**
     * Queues [orders] after any held, and starts the job or the service
     * if no loop runs and no start is pending. An attach's order can
     * come after the person left the app, once its picture is sealed;
     * [expect] started the job for it while the app was visible. A start
     * Android refuses answers every order not yet answered
     * `NotConnected`, so the picture stays owed.
     */
    fun handOut(context: Context, orders: List<PictureUploadOrder>) {
        val starts = lock.withLock {
            queue.addAll(orders)
            expected = maxOf(0, expected - orders.size)
            changed.signalAll()
            needsStart(context)
        }
        if (starts && !started(context.applicationContext)) {
            Log.w(TAG, "android refused the picture upload job")
            answerEveryWaiting(PictureUploadAnswer.NotConnected)
        }
    }

    /**
     * Dart is sending an attach while the app is visible: its order may
     * come only once the picture is sealed, after the person has left
     * the app, when Android would refuse to start the job. So the job
     * (or the service) is started now, and a loop with nothing queued
     * waits up to [EXPECT_WAIT_MILLIS] for the order instead of ending.
     * A start Android refuses here leaves the hand-out to start it.
     */
    fun expect(context: Context) {
        val starts = lock.withLock {
            expected += 1
            expectedUntil = System.nanoTime() +
                TimeUnit.MILLISECONDS.toNanos(EXPECT_WAIT_MILLIS)
            changed.signalAll()
            needsStart(context)
        }
        if (starts && !started(context.applicationContext)) {
            Log.w(TAG, "android refused the picture upload job early")
            lock.withLock { expected = 0 }
        }
    }

    /** Drops the orders named, or every one when [addresses] is null. */
    fun cancel(addresses: List<String>?) {
        lock.withLock {
            val drops: (String) -> Boolean =
                { addresses == null || it in addresses }
            queue.removeAll { drops(it.address) }
            answers.keys.removeAll { drops(it) }
            if (addresses == null) expected = 0
            sending?.takeIf { drops(it.address) }?.let {
                sending = null
                sender?.stop()
            }
            changed.signalAll()
        }
    }

    /** Every order held, each with its answer if one came. */
    fun held(): List<Pair<String, PictureUploadAnswer?>> = lock.withLock {
        val waiting = listOfNotNull(sending) + queue
        waiting.map { it.address to null } + answers.map { it.key to it.value }
    }

    /** The core has the answer for [address]; forget it. */
    fun taken(address: String) {
        lock.withLock {
            answers.remove(address)
            changed.signalAll()
        }
    }

    /**
     * Called by the job or the service when Android starts it. Nothing
     * queued and no order expected is Android starting it again after a
     * kill: this process holds nothing, so it ends at once (F158's).
     */
    fun begin(): Begun = lock.withLock {
        startPending = false
        when {
            running != null -> Begun.Busy
            queue.isEmpty() && !awaitingOrder() -> Begun.NothingHeld
            else -> {
                sentBefore = 0L
                sentOfCurrent = 0L
                Begun.Started(Run(++runs).also { running = it })
            }
        }
    }

    /**
     * The loop, on a thread of the caller's: sends the queue in order
     * and ends once it is empty and every answer is taken, or after
     * [TAKEN_WAIT_MILLIS] with answers no Dart took. [ended] runs on
     * the main thread when it ends by itself, and not after [stop].
     */
    fun send(run: Run, network: Network?, ended: () -> Unit) {
        while (true) {
            val order = next(run) ?: break
            val sender = PictureUploadSender(order, network) { sent ->
                sentOfCurrent = sent
            }
            lock.withLock { this.sender = sender }
            answered(order, sender.send())
        }
        if (!run.stopped) main.post(ended)
    }

    /**
     * Android stops [run]: the send in flight is answered by the phase
     * it was in, and every order still queued `NotConnected`.
     */
    fun stop(run: Run?) {
        lock.withLock {
            if (run == null || running !== run) return
            run.stopped = true
            sender?.stop()
            changed.signalAll()
        }
    }

    fun progress(): Progress = lock.withLock {
        val waiting = listOfNotNull(sending) + queue
        val total = sentBefore + waiting.sumOf { it.length }
        Progress(waiting.size, sentBefore + sentOfCurrent, total)
    }

    fun isRunning(run: Run): Boolean = lock.withLock { running === run }

    /**
     * The next order to send, or null when [run] ends. The end is
     * decided under the lock [handOut] reads, so an order that joins
     * after it starts another loop rather than waiting for this one.
     */
    private fun next(run: Run): PictureUploadOrder? {
        val dropped = lock.withLock {
            val taken = System.nanoTime() +
                TimeUnit.MILLISECONDS.toNanos(TAKEN_WAIT_MILLIS)
            while (!run.stopped && running === run) {
                queue.removeFirstOrNull()?.let {
                    sending = it
                    sentOfCurrent = 0L
                    return it
                }
                val left = waitedUntil(taken) - System.nanoTime()
                if (left <= 0) break
                changed.awaitNanos(left)
            }
            if (running === run) running = null
            if (!awaitingOrder()) expected = 0
            if (run.stopped) {
                expected = 0
                waitingAnswered(PictureUploadAnswer.NotConnected)
            } else {
                emptyList()
            }
        }
        dropped.forEach { post(it.address, PictureUploadAnswer.NotConnected) }
        return null
    }

    /**
     * Under the lock: how long a loop with nothing queued waits, for an
     * answer Dart has not taken ([taken]) or an order an attach is about
     * to hand out; 0 when it waits for neither.
     */
    private fun waitedUntil(taken: Long): Long = maxOf(
        if (answers.isEmpty()) 0L else taken,
        if (awaitingOrder()) expectedUntil else 0L,
    )

    /** Under the lock: an attach's order is still expected. */
    private fun awaitingOrder() =
        expected > 0 && System.nanoTime() < expectedUntil

    /**
     * Under the lock: whether an order or an expected one needs the job
     * or the service started. Not while a loop runs, which takes it, nor
     * while a start Android accepted is still to begin and Android still
     * holds the job.
     */
    private fun needsStart(context: Context): Boolean {
        if (running != null) return false
        if (startPending && stillScheduled(context)) return false
        return true
    }

    private fun stillScheduled(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
            context.getSystemService(JobScheduler::class.java)
                .getPendingJob(JOB_ID) != null

    private fun answered(
        order: PictureUploadOrder,
        answer: PictureUploadAnswer,
    ) {
        val kept = lock.withLock {
            sender = null
            if (sending !== order) return@withLock false
            sending = null
            sentBefore += order.length
            answers[order.address] = answer
            true
        }
        if (kept) {
            Log.i(TAG, "picture upload answered: ${described(answer)}")
            post(order.address, answer)
        }
    }

    /** Answers every queued order with [answer], since nothing sends it. */
    private fun answerEveryWaiting(answer: PictureUploadAnswer) {
        val waiting = lock.withLock { waitingAnswered(answer) }
        waiting.forEach { post(it.address, answer) }
    }

    /** Under the lock: the queue moved to [answers], as [answer]. */
    private fun waitingAnswered(
        answer: PictureUploadAnswer,
    ): List<PictureUploadOrder> {
        val waiting = queue.toList()
        queue.clear()
        waiting.forEach { answers[it.address] = answer }
        return waiting
    }

    private fun post(address: String, answer: PictureUploadAnswer) {
        main.post { listener?.invoke(address, answer) }
    }

    private fun started(context: Context): Boolean {
        val accepted = try {
            PictureUploadNotification.channels(context)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                scheduled(context)
            } else {
                ContextCompat.startForegroundService(
                    context,
                    Intent(context, PictureUploadService::class.java),
                )
                true
            }
        } catch (refused: RuntimeException) {
            val kind = refused.javaClass.name
            Log.w(TAG, "picture upload start refused: $kind")
            false
        }
        // Main thread, as begin() is: the start cannot have begun yet.
        if (accepted) lock.withLock { startPending = true }
        return accepted
    }

    /**
     * One job id: a job scheduled and not started yet may be scheduled
     * again, which only updates it; one running is never scheduled over,
     * because `schedule()` stops a running job of the same id.
     */
    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun scheduled(context: Context): Boolean {
        val unknown = JobInfo.NETWORK_BYTES_UNKNOWN.toLong()
        val bytes = lock.withLock { queue.sumOf { it.length } }
            .takeIf { it > 0 } ?: unknown
        val job = JobInfo.Builder(
            JOB_ID,
            ComponentName(context, PictureUploadJob::class.java),
        )
            .setUserInitiated(true)
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setEstimatedNetworkBytes(unknown, bytes)
            .build()
        val scheduler = context.getSystemService(JobScheduler::class.java)
        return scheduler.schedule(job) == JobScheduler.RESULT_SUCCESS
    }

    /** A status code, or the kind of no answer; never the body. */
    private fun described(answer: PictureUploadAnswer) = when (answer) {
        is PictureUploadAnswer.Response -> answer.status.toString()
        else -> answer.javaClass.simpleName
    }

    private const val TAG = "keepclone"
    private const val JOB_ID = 1

    /**
     * How long a loop waits for Dart to take an answer before it ends:
     * Dart may be gone (the activity destroyed), and a loop that waited
     * for ever would hold the process. The next engine's report takes
     * the answer.
     */
    private const val TAKEN_WAIT_MILLIS = 30_000L

    /**
     * How long a loop with nothing queued waits for the order of an
     * attach Dart sent: the seal of a large picture takes seconds, more
     * on a loaded phone. Past it the loop ends, and a late order starts
     * the job itself if the app is still visible.
     */
    private const val EXPECT_WAIT_MILLIS = 30_000L
}
