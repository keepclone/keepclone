---
id: ADR-0010
kind: decision
title: Toolchains are pinned in-repo
area: build
status: accepted
built: full
decided: 2026-07-31
revised: [2026-09-16]
rationale:
  - id: r1
    kind: logical
    claim: >-
      A contributor needs only some JDK to launch Gradle and `fvm` for
      the client; the build pins the real versions itself, so the
      versions travel with the repository rather than with the machine.
  - id: r2
    kind: logical
    claim: >-
      Gradle already resolves a JDK natively through toolchains and the
      foojay resolver, so a version manager beside it would duplicate
      what the build does and add a tool to install first.
alternatives:
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0010
binds:
  - mobile/.fvmrc
  - mobile/pubspec.yaml
  - frontend/.fvmrc
  - frontend/pubspec.yaml
  - backend/build.gradle.kts
  - backend/Dockerfile
  - core/rust-toolchain.toml
  - core/Cargo.lock
  - mobile/packages/keepclone_core/pubspec.yaml
---

# ADR-0010: Toolchains are pinned in-repo

Flutter via `fvm`; the JVM via the Gradle wrapper plus toolchains and the
foojay resolver, which downloads JDK 25 itself.

## Why

A contributor needs only *some* JDK to launch Gradle, and `fvm` for the
client — the build pins the real versions.

## Revisions

- **2026-09-16** — [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md) adds three
  toolchains to pin: Rust stable with `cargo-ndk` and the bridge's
  generator, the `wasm32` target with `wasm-bindgen`, and Node with Vite.
  Each lands pinned in the repository with the task that introduces it,
  with a row in `doc/toolbox.md`.
