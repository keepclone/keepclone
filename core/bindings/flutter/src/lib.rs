//! The core for the Flutter shell, through `flutter_rust_bridge`. `api`
//! is the hand-written surface the generator reads — the facade,
//! function for function — and `frb_generated` is what it wrote, which
//! is committed so that building and testing need no generator
//! installed. Nothing behind the facade is reachable from here.
//!
//! Regenerate with `flutter_rust_bridge_codegen generate` from
//! `mobile/packages/keepclone_core/`, whose `flutter_rust_bridge.yaml`
//! points back at this crate.

pub mod api;
// The thread that owns the session, and the port the shell fills.
// Neither is in `rust_input`: what crosses is `api`, and these two are
// what it is built out of.
mod actor;
mod secrets;
// The test database guard every crate's tests include, so the actor's
// tests get the next fix to it rather than drifting on a copy.
#[cfg(test)]
#[path = "../../../crates/keepclone-storage/tests/support/temporary_database.rs"]
mod temporary_database;
// Attribute overrides merged onto the scanned vocabulary. The stub
// enums are inhabited by nothing and only their attributes are read,
// which is what `dead_code` is about here.
#[allow(dead_code)]
mod third_party;
// The shell's one call into the core that is not the bridge: the TLS
// verifier's JVM context. `#[unsafe(no_mangle)]` is itself unsafe under
// edition 2024, and the crate denies `unsafe_code` for hand-written
// lines, so this module is the second and last place it is allowed.
#[cfg(target_os = "android")]
#[allow(unsafe_code)]
mod android;
// The generated wire code is `extern "C"` and touches raw pointers; the
// generator's own allow list covers its style, and this covers what the
// workspace forbids for hand-written code. Nothing else in the crate is.
#[allow(unsafe_code, clippy::unwrap_used, clippy::expect_used)]
mod frb_generated;
