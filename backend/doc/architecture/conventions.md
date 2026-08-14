# Conventions

- **Kotlin + Spring Boot 4.1, imperative MVC**, not WebFlux. Expected load
  is one person's devices; reactive complexity would buy nothing.
- **Java 25**, pinned by the Gradle toolchain and downloaded automatically
  by the foojay resolver
  ([ADR-0010](../../../doc/adr/0010-toolchains-pinned-in-repo.md)). A
  contributor needs any JDK to launch Gradle; the build pins the real one —
  the JVM counterpart to `fvm` in `frontend/`.
- **Flyway owns the schema.** Hibernate is set to `validate` and may never
  alter it. Migrations are immutable once merged; new ones go in
  `src/main/resources/db/migration/V<n>__<name>.sql`.
- **Tests run against real Postgres via Testcontainers.** The behaviour
  worth testing here — `on conflict`, advisory locks, the counter under
  concurrency — is Postgres behaviour, so an in-memory substitute would test
  something the production database does not do. This means `./gradlew test`
  needs Docker.
- **Tests drive the HTTP API, not services directly**, so they exercise the
  real wire contract including its JSON naming.
