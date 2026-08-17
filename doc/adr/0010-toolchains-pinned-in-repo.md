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
  - name: mise
    rejected_because: >-
      Another tool to install, duplicating what the Gradle wrapper plus
      toolchains and the foojay resolver already do natively.
  - name: .sdkmanrc
    rejected_because: >-
      Same cost as mise, and it pins only the JVM side while the client
      still needs fvm.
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
client — the build pins the real versions. Chosen over `mise` or
`.sdkmanrc`, which require installing another tool and duplicate what
Gradle already does natively.

Versions: Spring Boot 4.1, Java 25, Postgres 17, Kotlin per the Boot BOM.
