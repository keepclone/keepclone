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

Creates an account, enrols two devices with its key, stores key material and
reads it back from the other device, pushes from one, pulls from the other, and
verifies idempotency, echo suppression, and account isolation.
Standard library only, so it also runs in CI.

## API

| Endpoint                    | Body | Returns |
|-----------------------------|---|---|
| `GET /server/info`          | — | `{service, registration_open}` |
| `POST /accounts`            | — | `201 {account_id, api_key}` |
| `POST /auth/enrol`          | `{api_key, device_id}` | `{token, account_id, device_id}` |
| `GET /auth/devices`         | — | `[{id, device_id, created_at, last_seen_at, current}]` |
| `DELETE /auth/devices/{id}` | — | `204` |
| `GET /account/keys`         | — | `[{id, created_at, last_used_at?}]` |
| `POST /account/keys`        | — | `201 {id, api_key}` |
| `DELETE /account/keys/{id}` | — | `204` |
| `GET /account/key-material` | — | `{material_json}`, or `404 {error: "no_key_material"}` |
| `PUT /account/key-material` | `{material_json}` | `204` |
| `POST /sync/push`           | `{snapshots[]}` | `{seq_by_client_change_id, first_seq, last_seq}` |
| `POST /sync/pull`           | `{cursor: {value}}` | `{snapshots[], next_cursor}` |

`/sync/*` requires `Authorization: Bearer <token>`. The token never expires;
revoke a device by deleting its row in `auth_devices`.

There is no email and no password: an API key enrols a device and is then
discarded by the client, and the per-device token does everything else
([ADR-0019](../doc/adr/0019-api-keys-not-passwords.md)). An `api_key` is
returned exactly once, at the moment it is minted — only its hash is stored.

`POST /accounts` is refused with `registration_closed` when
`keepclone.account.registration.open` is false, which is what any publicly reachable
deployment should set. Device *names* are not here: they are personal data and
sync as an encrypted record instead.
