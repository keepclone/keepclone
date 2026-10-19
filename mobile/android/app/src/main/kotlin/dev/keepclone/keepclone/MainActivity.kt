package dev.keepclone.keepclone

import android.os.Bundle
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    /**
     * Hands the core's TLS verifier this process's JVM and application
     * context. Answered by `core/bindings/flutter/src/android.rs`;
     * returns 0 when the verifier is ready.
     *
     * Nothing about missing this is a build error — it is a handshake
     * failure at the first request — so the result is logged rather than
     * discarded.
     */
    private external fun initRustlsVerifier(context: Any): Int

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        System.loadLibrary(CORE_LIBRARY)
        val verifier = initRustlsVerifier(applicationContext)
        Log.i(TAG, "rustls verifier init=$verifier")
    }

    /** This engine's end of the picture uploads, let go with it. */
    private var pictureUploads: PictureUploadChannel? = null

    /**
     * The app's own channels: the clipboard copy that marks a secret,
     * the share sheet the log leaves the phone through, and the picture
     * uploads the platform carries after the person leaves the app.
     */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        SensitiveClipboard.register(messenger, applicationContext)
        LogShare.register(messenger, this)
        pictureUploads =
            PictureUploadChannel.register(messenger, applicationContext)
    }

    /**
     * The queue outlives the engine; only this engine's listener goes,
     * so answers that come meanwhile wait for the next engine's report.
     */
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        pictureUploads?.release()
        pictureUploads = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private companion object {
        /**
         * What `cargo ndk` wrote into `jniLibs/` and Gradle packed. The
         * Dart side loads the same library by the same name; loading it
         * twice is one mapping, and this load is what makes the JNI
         * symbol resolvable before Flutter has started.
         */
        const val CORE_LIBRARY = "keepclone_flutter"
        const val TAG = "keepclone"
    }
}
