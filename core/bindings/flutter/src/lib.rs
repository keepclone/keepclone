//! The core for the Flutter shell, through `flutter_rust_bridge`. `api`
//! is the hand-written surface the generator reads — the facade,
//! function for function — and `frb_generated` is what it wrote, which
//! is committed so that building and testing need no generator
//! installed. Nothing behind the facade is reachable from here.
//!
//! Regenerate with `flutter_rust_bridge_codegen generate` from
//! `frontend/packages/keepclone_core/`, whose `flutter_rust_bridge.yaml`
//! points back at this crate.

pub mod api;
// The generated wire code is `extern "C"` and touches raw pointers; the
// generator's own allow list covers its style, and this covers what the
// workspace forbids for hand-written code. Nothing else in the crate is.
#[allow(unsafe_code, clippy::unwrap_used, clippy::expect_used)]
mod frb_generated;
