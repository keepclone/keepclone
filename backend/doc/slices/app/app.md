# app — the entry point, and the configuration it boots with

`BackendApplication.kt` and the three `application*.yml` files. It is two
lines of Kotlin and about a hundred of YAML, and it imports nothing:
`@SpringBootApplication` finds the rest by scanning, so the composition
that would otherwise sit here is spread across the beans each slice
declares for itself.

## What it owns

```text
BackendApplication.kt          the main function, and the component scan
application.yml                everything that is true in every profile
application-local.yml          the profile ./gradlew bootRun uses
application-docker.yml         the profile the compose stack uses
```

Its test half is `BackendApplicationTests.kt`, which asserts that the
context loads — the one test that fails when a bean somewhere else cannot
be built.

## Why the YAML is here

Every slice owns its own `@ConfigurationProperties` class —
`RegistrationProperties`, `DeviceProperties`, `SyncProperties`,
`ApiVersionProperties` — so the *typed* half of a setting belongs to the
capability that reads it, and only the values are shared. `application.yml`
is therefore one artifact that every slice contributes keys to, the same
shape the client's `AppDatabase` has: it belongs to the thing that boots,
not to any one capability.

`config/` is the neighbouring slice and is not this one. It holds the beans
that wire the security chain and map errors; nothing in it is read from a
profile.

## What a change here obliges

Adding a `keepclone.*` key means adding it to the properties class of the
slice that reads it, in the same pass — Spring binds by name and a key with
no property behind it is silently ignored. A key that differs between the
two profiles is worth a comment saying which one is the real deployment.
