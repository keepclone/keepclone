//! What the shell has to call before the core opens its first
//! connection on Android (ADR-0042).
//!
//! `rustls-platform-verifier` reaches Android's `X509TrustManager`
//! through a Kotlin class it ships as an AAR, and that class can only be
//! found through a `JNIEnv` and the application `Context` — which only
//! the JVM side has. So the shell calls in, rather than the core
//! reaching out: `MainActivity.onCreate` loads the library and then
//! calls `initRustlsVerifier(applicationContext)`, and everything the
//! core does afterwards trusts what the person's phone trusts.
//!
//! Missing this call is not a build error. It is a handshake failure at
//! the first request, on a device, with a message about certificates.

use jni::objects::JObject;
use jni::sys::jint;
use jni::{EnvUnowned, Outcome};

/// The verifier is ready.
const READY: jint = 0;
/// The verifier refused the context it was handed.
const VERIFIER_REFUSED: jint = 1;
/// The JVM refused the call, or the call panicked.
const JVM_REFUSED: jint = 2;

/// Hands the verifier the JVM it runs in, and answers with one of the
/// three codes above. The Kotlin side logs whichever it gets, because
/// the alternative is finding out at the first request.
///
/// The name is JNI's: `Java_` plus the fully qualified class with `.`
/// turned into `_`, plus the method. `dev.keepclone.keepclone` has no
/// underscore in it, so none of JNI's `_1` escaping is needed — which is
/// worth keeping when the package name is ever chosen again.
///
/// Kotlin declares it on `MainActivity` as an instance method, not in a
/// companion object, so JNI's second argument is the activity it was
/// called on rather than a class.
///
/// # Safety
///
/// Called by the JVM through JNI with the arguments JNI guarantees; it
/// is not callable from Rust. `with_env` catches a panic rather than
/// letting one unwind into the JVM, which would abort the process.
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_keepclone_keepclone_MainActivity_initRustlsVerifier<
    'caller,
>(
    mut unowned_env: EnvUnowned<'caller>,
    _activity: JObject<'caller>,
    context: JObject<'caller>,
) -> jint {
    let outcome = unowned_env
        .with_env(|env| -> jni::errors::Result<jint> {
            Ok(
                match rustls_platform_verifier::android::init_with_env(
                    env, context,
                ) {
                    Ok(()) => READY,
                    Err(_) => VERIFIER_REFUSED,
                },
            )
        })
        .into_outcome();
    match outcome {
        Outcome::Ok(code) => code,
        _ => JVM_REFUSED,
    }
}
