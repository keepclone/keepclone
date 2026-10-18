# keepclone backend

The sync server for [keepclone](../README.md): Spring Boot 4.1 + Kotlin,
Postgres, self-hosted.

See [`doc/architecture.md`](doc/architecture.md) for how it works and why.

## Run it

The compose file is at the **repository root**, one directory up, because
the deployment is more than this server: Postgres beside it, and the
browser's client in an image of its own once `F099` builds it
([ADR-0038](../doc/adr/0038-one-rust-core-and-a-shell-per-platform.md)).

```shell
cd .. && docker compose up --build -d
curl localhost:8080/actuator/health
```

That is the whole deployment: Postgres and the backend on `:8080`. The
Android app points at the API's URL; nothing listens on `:9090` until
the browser's client exists.
[`doc/architecture/deployment.md`](../doc/architecture/deployment.md) has
the ports, the one allowed origin and the two reverse-proxy layouts.

**This image contains no client.** Its build context is `backend/` and
nothing in it knows what a browser's files are.

**Before exposing it beyond your own network:** `cp .env.example .env` and
set `POSTGRES_PASSWORD` there before the first `up` (it lives at the
repository root, beside the compose file, and Postgres only reads the
password while it initialises its volume), set `KEEPCLONE_WEB_URL` to the
origin a browser will actually use, put TLS in front of it, and consider
disabling open registration — the defaults assume a private LAN or
WireGuard subnet. The app joins an `https://` address with nothing
asked and an `http://` one only once the person ticks a box beside a
warning;
[`doc/architecture/deployment.md`](../doc/architecture/deployment.md),
"What the app accepts, and the way to https:// at home", has why and
the two ways to a certificate the phone trusts.

**The proxy that terminates TLS is also where the request rate is bounded.**
The application has no rate limiter of its own, deliberately
([ADR-0035](../doc/adr/0035-an-accounts-storage-is-bounded.md) §5): a
publicly reachable server needs the proxy anyway, and bounding rate there is
a few lines of its configuration rather than a second, in-memory place to be
wrong. With nginx, one bound per client address and one per bearer token:

```nginx
# in http { }: a request without a token has an empty key, which nginx does
# not count against the token zone -- the address zone still bounds it
limit_req_zone $binary_remote_addr zone=keepclone_ip:10m    rate=10r/s;
limit_req_zone $http_authorization zone=keepclone_token:10m rate=5r/s;

server {
    listen 443 ssl;
    # ssl_certificate, ssl_certificate_key ...

    # nginx refuses bodies over 1m by default. 11m is for the default
    # per-blob cap of 10 MB, with room to spare; it has to move with
    # KEEPCLONE_ATTACHMENT_MAX_BLOB_SIZE ("Bounding one blob" below).
    client_max_body_size 11m;

    location / {
        limit_req zone=keepclone_ip    burst=50 nodelay;
        limit_req zone=keepclone_token burst=50 nodelay;
        # nginx answers 503 unless told otherwise
        limit_req_status 429;
        proxy_pass http://127.0.0.1:8080;
    }
}
```

A device polls every few seconds and flushes in short bursts, so the burst
matters more than the rate. The 429 is one the client already treats as
temporary: it pauses, resumes on the next tick and holds no row against it
([ADR-0028](../doc/adr/0028-outbox-gate.md)).

### Bounding what an account stores

Unbounded by default: on a private network the disk is the ceiling. To hold
every account to a limit, start the backend with
`keepclone.account.storage.default-bytes` set — through Compose, the
`KEEPCLONE_ACCOUNT_STORAGE_DEFAULT_BYTES` variable, which it passes on only
when the shell sets it:

```shell
KEEPCLONE_ACCOUNT_STORAGE_DEFAULT_BYTES=5GB docker compose up -d   # at the root
```

A limit for one account is two columns on its row, and no endpoint sets
them; write them by hand. `storage_limit_until` null means the limit does
not lapse, and once a set one passes the account falls back to the default:

```sql
update accounts
set storage_limit_bytes = 21474836480, storage_limit_until = null
where id = '<account id>';
```

A push that would carry an account past its limit has that record refused as
`account_full` while the rest is stored, and an upload answers **507**.
Purging, blob collection and replacing key material are never refused, so a
full account can always free itself
([`doc/architecture/api.md`](doc/architecture/api.md)).

### Bounding one blob

10 MB by default, counted as sealed. `keepclone.attachment.max-blob-size`
moves it — through Compose, `KEEPCLONE_ATTACHMENT_MAX_BLOB_SIZE`, passed on
the same way:

```shell
KEEPCLONE_ATTACHMENT_MAX_BLOB_SIZE=500KB docker compose up -d   # at the root
```

**500 MB is the highest cap.** Postgres stores a blob as one `bytea`
value, which holds at most 1 GB and is read back at two characters per
byte, so a larger blob could not be handed back to a device. Set above
500 MB, or negative, the backend does not start: its log
(`docker compose logs backend`) names
`keepclone.attachment.max-blob-size` and the 500 MB limit, and Compose
restarts it, again and again.

The server publishes the number on `/server/info` as `max_blob_bytes`, and
a device reads it once per launch and refuses a picture over it before
sealing it. A picture sealed before the number was lowered is refused with
**413** on its upload, for good.

That 413 reaches the phone however far over the cap the picture is. The
server reads the rest of a refused picture and throws it away, up to
500 MB, the highest cap, so the connection stays open until the phone
has sent it all and read the answer. It does so whatever the cap is set
to, and there is nothing to set for it
(`server.tomcat.max-swallow-size`, set once in `application.yml`).

A reverse proxy in front has to let a body over the cap through,
whatever the cap is set to: raise its body limit with the cap, with
room to spare (for nginx, `client_max_body_size` in the sample above).
The phone checks a picture against the server's number and cannot see
the proxy's. A picture between the two is refused by the proxy, and
the request never reaches the server. The phone keeps the picture and
sends it again, the whole of it, on every sync, and shows it as not
uploaded and the last sync as failed. One of two things follows for the
pictures attached after it. If the proxy answers 413, they still go up
when they are under the proxy's limit. If the proxy drops the
connection instead, every one of them on that phone waits until the
proxy lets that one through. The server logs nothing of this; the
proxy's log shows it (nginx: `client intended to send too large body`).

Raising the proxy's limit afterwards is all it takes: the next sync
sends the waiting pictures, with nothing for the person to do.

Only the server's own 413 marks a picture too large for good, and the
phone knows it by its body. A proxy that replaces the server's error
pages with its own (nginx: `proxy_intercept_errors`) hides that body,
and a picture the server refused is then sent again on every sync
instead. Let the server's 413 through unchanged.

### When the nightly clean-up runs

Once a day, at 04:00 by default, the backend drops what no device needs
any more: the deleted notes' tombstones every device has already pulled,
and its record of how far each signed-out or revoked device had pulled
([tombstone collection](doc/architecture/tombstone-collection.md)).
It only frees storage; nothing a device does waits for it.
`keepclone.sync.maintenance-cron` moves it — through Compose,
`KEEPCLONE_SYNC_MAINTENANCECRON`, passed on the same way:

```shell
KEEPCLONE_SYNC_MAINTENANCECRON="0 0 2 * * *" docker compose up -d  # at the root
```

The value is a Spring cron expression: six fields, seconds first, so the
default is `0 0 4 * * *`. Quote it: it holds spaces and `*`. A
five-field crontab value such as `0 4 * * *` stops the backend from
starting at all: it logs `Cron expression must consist of 6 fields` and
Compose restarts it, again and again. The hour is read on the
container's clock, which is UTC: nothing in the image or the compose
file sets a time zone, so 04:00 is 04:00 UTC whatever the host's zone.
Devices silent for 90 days are signed out at 03:30
([`doc/architecture/authentication.md`](doc/architecture/authentication.md)),
so a device signed out today is usually gone by tonight's clean-up;
running the clean-up before the sign-out delays a collection by a day and
loses nothing.

The backend logs a line only when the pass did something —
`collected 2 delivered tombstone(s)`, for one — so a quiet log on a
server where nothing was deleted does not mean it did not run.

### Backing up, and restoring from a backup

Back up the whole database, and restore it whole: the notes, the
accounts' keys and the sync tables belong together
([`doc/security.md`](../doc/security.md), "For people running this"). With
the compose stack, from the repository root:

```shell
docker compose exec -T db pg_dump -U keepclone -Fc keepclone > keepclone.dump
docker compose exec -T db pg_restore -U keepclone -d keepclone \
    --clean --if-exists --single-transaction < keepclone.dump
```

**Restoring is supported, and the devices put right what it took
back** ([ADR-0045](../doc/adr/0045-a-restored-log-is-found-by-its-identity.md)).
A device still signed in names, on its next sync, a place in the log the
restored database does not reach; the server answers that the log
restarted, and the device reads it again from the start and sends back
every note it holds, the ones written after the backup included. Every
other device learns of it from the same answer. Nothing is asked of
anyone. What to tell the people you host for:

- a device that first signed in after the backup is signed out, since its
  sign-in is not in the backup, and has to sign in again;
- a note deleted for good after the backup comes back, as the backup had
  it, and has to be deleted again;
- a picture added after the backup stays missing (B231).

The backend needs no restart for it, and logs nothing about it.

### A stack of your own

The compose file fixes `name: keepclone`, so the stack above is
machine-wide: every checkout on this machine shares it, and rebuilding it
to suit one branch replaces the one everybody else is using. Where that
matters — a check that has to run against *this* branch's server — give
the stack its own project name and its own port instead of rebuilding the
shared one:

```shell
WEB_PORT=9091 BACKEND_PORT=8091 docker compose -p keepclone-mine up --build -d
curl localhost:8091/actuator/health
```

`-p` overrides the name in the file, so the containers, the network and the
database volume are all separate; both ports are already what the file
publishes on. Move both, not one: the allowed origin defaults from
`WEB_PORT`, so a stack with only the backend moved allows the shared
stack's origin. Everything that talks to a server takes
an address, so point the check at it — `smoke_test.py --base-url` and
`--web-url`, and `golden_path_check.py --server-url`. Take it down with
the same project name, and `-v` so its database goes with it:

```shell
docker compose -p keepclone-mine down -v
```

A stack of your own is also the only one to start bounded. The smoke test
drives the two storage refusals only when told the default the stack was
started with, since it cannot read the database to find out — and starting
the shared stack bounded would hold everybody else's accounts to it:

```shell
KEEPCLONE_ACCOUNT_STORAGE_DEFAULT_BYTES=4096 WEB_PORT=9091 BACKEND_PORT=8091 \
    docker compose -p keepclone-mine up --build -d
cd backend && python3 tool/smoke_test.py --base-url http://localhost:8091 \
    --web-url http://localhost:9091 --storage-default-bytes 4096
```

## Develop

Requires any JDK 17+ to launch Gradle and a running Docker daemon (for
Testcontainers). The build downloads and pins JDK 25 itself, so there is
nothing else to install.

```shell
./gradlew test        # unit + integration tests against real Postgres
./gradlew bootRun --args='--spring.profiles.active=local'
```

`local` expects a Postgres on `localhost:5432` —
`cd .. && docker compose up db -d` provides one.

## Check it end to end

```shell
cd .. && docker compose up --build -d
cd backend && python3 tool/smoke_test.py
```

Creates an account, enrols two devices, and drives every endpoint in the
table below: key material, push and pull, deletion and both purges, key
management, account isolation and version negotiation — and the storage
limit a fresh account is told of, plus both refusals on a stack started
with `--storage-default-bytes` ([a stack of your own](#a-stack-of-your-own)).

Its last section is about a browser: `--web-url` names the one origin
the API must allow, and it checks the preflight pair that makes a
browser's calls to this API work at all.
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
| `GET`    | `/server/info`               | — | — | — | `{service, registration_open, api_version, min_api_version, max_blob_bytes}` | |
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
