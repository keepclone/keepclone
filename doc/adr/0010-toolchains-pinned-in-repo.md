# ADR-0010: Toolchains are pinned in-repo

- **Status:** Accepted, built
- **Decided:** 2026-07-31

Flutter via `fvm`; the JVM via the Gradle wrapper plus toolchains and the
foojay resolver, which downloads JDK 25 itself.

## Why

A contributor needs only *some* JDK to launch Gradle, and `fvm` for the
client — the build pins the real versions. Chosen over `mise` or
`.sdkmanrc`, which require installing another tool and duplicate what
Gradle already does natively.

Versions: Spring Boot 4.1, Java 25, Postgres 17, Kotlin per the Boot BOM.
