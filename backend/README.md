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

**Before exposing it beyond your own network:** `cp .env.example .env` and
set `POSTGRES_PASSWORD` there before the first `up` (Postgres only reads it
while it initialises its volume), put TLS in front of it, and consider
disabling open registration — the defaults assume a private LAN or
WireGuard subnet.

### A stack of your own

The compose file fixes `name: keepclone`, so the stack above is
machine-wide: every checkout on this machine shares it, and rebuilding it
to suit one branch replaces the one everybody else is using. Where that
matters — a check that has to run against *this* branch's server — give
the stack its own project name and its own port instead of rebuilding the
shared one:

```shell
BACKEND_PORT=8091 docker compose -p keepclone-mine up --build -d
curl localhost:8091/actuator/health
```

`-p` overrides the name in the file, so the containers, the network and the
database volume are all separate; `BACKEND_PORT` is already what the file
publishes on. Everything that talks to a server takes an address, so point
the check at it — `smoke_test.py --base-url`,
`golden_path_check.py --server-url`, and the client's live sync check
through its `--dart-define`. Take it down with the same project name, and
`-v` so its database goes with it:

```shell
docker compose -p keepclone-mine down -v
```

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

Creates an account, enrols two devices, and drives every endpoint in the
table below: key material, push and pull, deletion and both purges, key
management, account isolation and version negotiation.
Standard library only, so it also runs in CI.

## API

**Auth** requires `Authorization: Bearer <token>`. The token never expires; revoke
a device by deleting its row in `auth_devices`.
There is no email and no password: an API key enrols a device and is then
discarded by the client, and the per-device token does everything else
([ADR-0019](../doc/adr/0019-api-keys-not-passwords.md)). An `api_key` is
returned exactly once, at the moment it is minted — only its hash is stored.

**Ver** requires a `Keepclone-Api-Version` header; below this server's floor —
or absent — is refused with **426**
`{error: "api_version_too_old", api_version, min_api_version}`
([ADR-0029](../doc/adr/0029-api-version-negotiation.md)).
`/actuator/health` needs neither.

| Method   | Endpoint                     | Auth | Ver | Body | Returns | Comment |
|----------|------------------------------|:--:|:--:|---|---|---|
| `GET`    | `/server/info`               | — | — | — | `{service, registration_open, api_version, min_api_version}` | |
| `POST`   | `/accounts`                  | — | ✓ | — | `201 {account_id, api_key}` | Refused with `registration_closed` when `keepclone.account.registration.open` is false — what any publicly reachable deployment should set |
| `POST`   | `/auth/enrol`                | — | ✓ | `{api_key, device_id}` | `{token, account_id, device_id}` | |
| `GET`    | `/auth/devices`              | ✓ | ✓ | — | `[{id, device_id, created_at, last_seen_at, current}]` | Device *names* are not here: they are personal data and sync as an encrypted record instead. |
| `DELETE` | `/auth/devices/{id}`         | ✓ | ✓ | — | `204` | |
| `GET`    | `/auth/keys`                 | ✓ | ✓ | — | `[{id, created_at, last_used_at?}]` | |
| `POST`   | `/auth/keys`                 | ✓ | ✓ | — | `201 {id, api_key}` | |
| `DELETE` | `/auth/keys/{id}`            | ✓ | ✓ | — | `204` | |
| `GET`    | `/account/key-material`      | ✓ | ✓ | — | `{material_json}`, or `404 {error: "no_key_material"}` | |
| `PUT`    | `/account/key-material`      | ✓ | ✓ | `{material_json}` | `204` | |
| `POST`   | `/sync/push`                 | ✓ | ✓ | `{snapshots[]}` | `{seq_by_client_change_id, first_seq?, last_seq?, rejected[]}` | Stores per record, not per request: a refusal comes back in `rejected` with a stable reason code while its siblings store, which is why the status stays 200 ([ADR-0028](../doc/adr/0028-outbox-gate.md)); `first_seq` and `last_seq` are absent on an idempotent replay |
| `POST`   | `/sync/pull`                 | ✓ | ✓ | `{cursor: {value}}` | `{snapshots[], next_cursor}` | |
| `POST`   | `/sync/records:fetch`        | ✓ | ✓ | `{record_ids[]}` | `{snapshots[], next_cursor}` | |
| `DELETE` | `/sync/records/{recordId}`   | ✓ | ✓ | — | `{purged_count}` | |
| `POST`   | `/sync/snapshots:purge`      | ✓ | ✓ | `{seqs[]}` | `{purged_count}` | |
