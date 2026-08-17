---
id: ADR-0010
kind: decision
title: Toolchains are pinned in-repo
area: build
status: accepted
built: full
decided: 2026-07-31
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
#   bin/cairn adr graph ADR-0010
binds:
  - frontend/.fvmrc
  - frontend/pubspec.yaml
  - backend/build.gradle.kts
  - backend/Dockerfile
---

# ADR-0010: Toolchains are pinned in-repo

Flutter via `fvm`; the JVM via the Gradle wrapper plus toolchains and the
foojay resolver, which downloads JDK 25 itself.

## Why

A contributor needs only *some* JDK to launch Gradle, and `fvm` for the
client — the build pins the real versions.
