# keepclone backend

The sync server for [keepclone](../README.md): Spring Boot 4.1 + Kotlin,
Postgres, self-hosted.

See [`doc/architecture.md`](doc/architecture.md) for how it works and why.

## Run it

```shell
docker compose up --build -d
curl localhost:8080/actuator/health
```

That is the whole deployment: Postgres plus the backend, with the schema
migrated on startup. The client then points at `http://<this-host>:8080`.

**Before exposing it beyond your own network:** change `POSTGRES_PASSWORD`
(see `docker-compose.yml`), put TLS in front of it, and consider disabling
open registration — the defaults assume a private LAN or WireGuard subnet.

## Develop

Requires any JDK 17+ to launch Gradle and a running Docker daemon (for
Testcontainers). The build downloads and pins JDK 25 itself, so there is
nothing else to install.

```shell
./gradlew test        # unit + integration tests against real Postgres
./gradlew bootRun --args='--spring.profiles.active=local'
```

`local` expects a Postgres on `localhost:5432` — `docker compose up db -d`
provides one.

## Check it end to end

```shell
docker compose up --build -d
python3 tool/smoke_test.py
```

Registers an account, logs in two devices, pushes from one, pulls from the
other, and verifies idempotency, echo suppression, and account isolation.
Standard library only, so it also runs in CI.

## API

| Endpoint | Body | Returns |
|---|---|---|
| `POST /auth/register` | `{email, password}` | `201 {account_id, email}` |
| `POST /auth/login` | `{email, password, device_id, device_name?}` | `{token, account_id, device_id}` |
| `POST /sync/push` | `{note_changes[], document_changes[]}` | `{server_version_by_entity_id}` |
| `POST /sync/pull` | `{cursor: {value}}` | `{changes[], next_cursor}` |

`/sync/*` requires `Authorization: Bearer <token>`. The token never expires;
revoke a device by deleting its row in `devices`.
