# Backend Architecture

How the sync server is built. **The sync model itself is not described
here** — it spans both sides of the wire, so it lives once in
[`doc/architecture.md`](../../doc/architecture.md) at the repo root, with the
reasoning in [`doc/adr/`](../../doc/adr/README.md). Read that first; this
covers only what is local to the backend.

## What this is

The sync server for keepclone. It has exactly three jobs:

1. **Storage** — durably keep the snapshots clients push.
2. **Auth and isolation** — know who is asking, and never let one account
   see another's data.
3. **Distribution** — hand a device the snapshots its siblings made.

A *record* is whatever a client puts in it — a note, the account's label set,
its settings. The server cannot tell which
([ADR-0018](../../doc/adr/0018-records-on-the-wire.md)), and nothing here
should ever be written as though it could.

Everything it does *not* do is as deliberate as what it does. It never
parses note content, never merges documents, never decides what a change
means. Those are client concerns
([ADR-0001](../../doc/adr/0001-server-never-reads-note-content.md)), and
keeping them there is what makes everything else hang together.

## Slices

```
com.keepclone.backend
  config/     security chain, error mapping — composition, no wire contract
  server/     GET /server/info and the API version floor it enforces
  account/    the account and its opaque documents; registration
  auth/       credentials in both forms, and the act of proving one
  sync/       push, pull, purge, the snapshot log, and its own device cursors
```

Cut on one axis — the capability — and each slice holds the tables that
answer for it ([ADR-0025](../../doc/adr/0025-backend-slices-own-their-tables.md)).
An earlier layout named `account/` and `device/` after tables and `auth/`
after a capability owning none, which produced a package cycle: the
capability had nowhere to put its data access, so it reached into theirs and
they reached back.

The line between `account/` and `auth/` is *the account and what it holds*
against *what may reach it*. That is why `AccountKey` and `Device` sit
together in `auth/` beside the `OpaqueSecrets` that issues both, and why the
URL space says `/auth/keys` and `/auth/devices`.

Where one slice needs something from another it calls a narrow published
class, and the arrow points one way:

| Edge | Port |
|---|---|
| server → account | `RegistrationPolicy.isOpen()` |
| account → auth | `AccountKeyService.mint(accountId)` |
| sync → auth | `DeviceDirectory.existing(deviceRowIds)` |
| sync → auth | `DeviceDirectory.enrolledSince(instant, limit)` |

`auth/` imports no other slice, and nothing points into `sync/`.

Inside a slice it is small and layered on purpose: controller → service →
repository, no hexagonal ceremony for an application whose domain logic is
"append a row, read a range". A repository is named after the rows it holds
and a table after the slice that owns them, so the two meet in the middle:
`SnapshotsRepository` is the only way to `sync_snapshots`, and
`DeviceCursorsRepository` the only way to `sync_device_cursors`.

**Two persistence styles, deliberately.** Accounts, keys and devices are
mutable entities with identity, so they use Spring Data JPA. Sync's two tables
are read by keyset scan and written with `insert … on conflict do nothing
returning` and `greatest(…)` upserts, which JPA cannot express — so
`SnapshotsRepository` and `DeviceCursorsRepository` use `JdbcClient` and plain
SQL. Each is used where it is actually the better tool; do not "unify" them.

## Persistence

| Table                  | Owner | Purpose |
|------------------------|---|---|
| `accounts`             | `account/` | a random id and the per-account `seq` counter; no personal data at all |
| `account_key_material` | `account/` | the account's wrapped keyring, one opaque document per account |
| `account_keys`         | `auth/` | hashed API keys, one-to-many per account |
| `auth_devices`         | `auth/` | one row per installation; hashed bearer token, last seen, which key enrolled it — deliberately no name, and no sync state |
| `sync_snapshots`       | `sync/` | the append-only log: one row per record version |
| `sync_device_cursors`  | `sync/` | how far each device has pulled |
| `sync_maintenance`     | `sync/` | one row: where the daily pass last looked for new devices |

Migrations are immutable and a change is a new `V<n>__<name>.sql`.

### Five details that are load-bearing

**Sequence allocation.** `seq` comes from a counter column on `accounts`,
incremented inside the account's advisory lock. Not a Postgres sequence: a
sequence does not roll back, so a failed push burns numbers and leaves holes
a client cannot distinguish from a concurrent write. Not `max(seq) + 1`
either, which walks backwards the moment a note is purged and reissues
numbers already handed out.

**The advisory lock.** `push` takes `pg_advisory_xact_lock` on the account
so that sequence order equals commit order. Without it two concurrent pushes
can commit out of order, and a reader that saw the higher sequence first
would advance its cursor past a change it never received — losing it
silently. Contention is a non-issue at one person's handful of devices, and
it buys a cursor that can actually be trusted.

**The order of `pull`'s two reads.** `pull` reads the account's high-water
mark *before* it reads its page of rows, and that order is load-bearing.
Each statement in a READ COMMITTED transaction sees its own snapshot, so a
push committing between the two reads has to land on one side or the other.
Read the mark last and it counts that push while the page does not contain
it: the returned cursor moves past a row the caller never received, and
because the cursor only goes forward, no later pull can ask for it again —
the change is lost for good. Read the mark first and it can only be stale,
which is safe: sequences are allocated under push's advisory lock, so a
committed mark of `M` means every row up to `M` is already visible to the
query that follows. `pull` deliberately does not take that lock itself — the
early read gives the same guarantee without blocking every write behind a
read that runs every five seconds per device.

**Idempotency.** `(account_id, client_change_id)` is unique, and
`client_change_id` is a client-generated UUID. A push whose response was
lost — a phone that dropped off wifi mid-sync — can be replayed verbatim:
the insert becomes a no-op and the ack is unchanged. Keep both the
constraint and `on conflict do nothing returning`.

**A pull writes its cursor even when it delivers nothing.** The empty page is
the branch every caught-up device takes, and it is what creates a device's
cursor row in the first place. Until that row exists the device is invisible
to tombstone collection, so skipping the write on an empty page would let a
tombstone be dropped before the device it was meant for ever asked.

## Tombstone collection

A tombstone may only be dropped once every device on its account has pulled
past it, so collection is really a question about the *set* of cursors: is
this the right set to take the minimum of? Two things can make it wrong — a
device that enrolled and never pulled has no row, and a device that was
signed out leaves one behind — and sync fixes both by asking, on a daily
pass, before it collects:

1. **Seed.** `DeviceDirectory.enrolledSince(watermark, limit)` for devices
   that enrolled since the pass last looked, each given a cursor at 0.
2. **Sweep.** Page over `sync_device_cursors` and ask
   `DeviceDirectory.existing(page)`, dropping the ids auth no longer has.
3. **Collect.** For each account the log says holds a tombstone, take the
   lowest cursor on it and purge everything at or below.

None of it is required for correctness — nothing here loses data, it only
reclaims storage — which is what makes a self-healing sweep the right shape
rather than a `DeviceRevoked` / `DeviceEnrolled` event that auth would have
to remember to publish
([ADR-0025](../../doc/adr/0025-backend-slices-own-their-tables.md)).

Three details in that are easy to get wrong:

- **`created_at`, not an update time.** Re-enrolling from a known device
  rotates its token on the existing row; that device already has a cursor and
  is not new to anyone asking.
- **The watermark is an optimization, not a mechanism.** Seeding is `insert …
  on conflict do nothing`, so a stale or reset one costs a wasted query. The
  pass deliberately re-asks over an overlapping window, because `created_at`
  is stamped when the entity is constructed rather than when it commits — a
  row can appear bearing a timestamp an earlier pass already swept past, and
  an exact `>` would skip it permanently.
- **No cursors at all means collect nothing.** That is the fail-safe: a
  lookup that goes wrong collects *less*, and a tombstone kept too long costs
  storage while one dropped too early costs a note that comes back from the
  dead.

## Authentication

Two secrets, deliberately unrelated
([ADR-0019](../../doc/adr/0019-api-keys-not-passwords.md)). An **API key**
enrols a device; an **opaque per-device bearer token** — not a JWT
([ADR-0003](../../doc/adr/0003-opaque-per-device-tokens.md)) — authenticates
every request after that.

There is no email and no password. An account is a random id owning opaque
blobs, which keeps personal data out of a server whose whole premise is that
it cannot read anything.

At enrolment the server generates 256 random bits, stores their SHA-256 on the
device row, and returns the token once. The client keeps it in the platform
keychain (`flutter_secure_storage`) and sends it on every call, and **discards
the API key** — so a stolen unlocked device yields one revocable token rather
than the account's credential.

- **No expiry, no refresh flow.** A notes app should not ask you to sign in
  again, and a never-expiring token is the honest way to say that.
- **Revocation is real.** Deleting a device row signs it out immediately. A
  stateless JWT cannot do that without a blocklist, which gives back the
  statelessness it was chosen for.
- **Hashing is SHA-256, not BCrypt**, because the input is full-entropy
  random output — a slow KDF would only tax every request without making a
  2^256 search meaningfully harder. Keys and tokens are the same kind of
  object and share one implementation, `OpaqueSecrets`. With no guessable
  secret left in the auth path, there is nothing for a timing-parity decoy to
  protect either.
- **Keys and devices are separate lists.** Revoking a key stops future
  enrolments; it deliberately does not sign out the devices that key already
  enrolled, or rotating one would become a mass logout. Each device records
  which key let it in.

Cost: one indexed lookup per request. At this scale, irrelevant; in exchange
the whole refresh-token apparatus never has to be built. This mirrors how
Immich handles the same problem.

**`last_seen_at` is written when a request authenticates**, not when it
syncs, throttled by `keepclone.auth.device.last-seen-refresh-interval` (5
minutes) because the client polls every five seconds and nothing reads
liveness at that resolution. So it means "this device called the server",
which is what the inactivity sign-out should be measuring.

**Signing out is not purely a security action.** A device that never reports
back would pin every tombstone on its account forever, so `auth/` signs out
anything silent past `keepclone.auth.device.inactive-after` (90 days) on its
own daily schedule, `keepclone.auth.device.sign-out-cron` (03:30), half an
hour before sync's `keepclone.sync.maintenance-cron` (04:00). The two used to
run inline, in that order, and no longer have to: sync notices the device is
gone on whichever pass comes next, and a late sign-out costs one more pass.
Ninety days is therefore also the ceiling on how long a deleted note's
tombstone can survive
([ADR-0003](../../doc/adr/0003-opaque-per-device-tokens.md)).

Registration is open **by default**, because the deployment target is a
private network where reachability is the real gate
([ADR-0004](../../doc/adr/0004-registration-is-open.md)). Set
`keepclone.account.registration.open: false` for anything publicly reachable and hand
out keys yourself; the unauthenticated `GET /server/info` tells the client
which mode it is talking to, which it needs anyway to confirm an address
before anyone pastes a secret into it.

**Device names are not stored here.** A name like "work laptop" is personal
data, so it lives in the account's encrypted `auch_devices` record and the devices
list is assembled client-side: the server supplies identity, last-seen and
which row is the caller, the record supplies names.

## The API

All JSON, all snake_case on the wire (Kotlin DTOs stay camelCase; Jackson
bridges them via one property in `application.yml`).

| Endpoint | Purpose |
|---|---|
| `GET /server/info` | identify the server, whether it creates accounts, and the API versions it speaks and requires |
| `POST /accounts` | create an account, returning its first API key |
| `POST /auth/enrol` | trade an API key for this device's token |
| `GET /auth/devices` | the account's devices, without their names |
| `DELETE /auth/devices/{id}` | sign a device out for good |
| `GET /auth/keys` | the account's API keys, without revealing them |
| `POST /auth/keys` | mint a key, returned exactly once |
| `DELETE /auth/keys/{id}` | revoke a key |
| `GET /account/key-material` | the account's wrapped keyring, for a device that is unlocking |
| `PUT /account/key-material` | replace it, after a passphrase change |
| `POST /sync/push` | store snapshots, get back the `seq` range they occupied and what was refused |
| `POST /sync/pull` | get snapshots after a cursor |
| `POST /sync/records:fetch` | get named records by id, for bootstrap |
| `DELETE /sync/records/{recordId}` | purge a record: all its rows, plus a tombstone |
| `POST /sync/snapshots:purge` | purge specific versions by `seq` |

`push` and `pull` mirror the client's `SyncTransport` exactly — that
interface is the specification this was built to satisfy.

**`/auth` is a mixed-authentication prefix.** `POST /auth/enrol` is anonymous
because a device that has not enrolled has nothing to authenticate with,
while the two credential-management routes beside it are not. The chain lists
every public path individually and by method; a `/auth/**` permitAll would
hand an anonymous caller the account's keys, so
`CredentialManagementApiTest` asserts the 401 and says so in the test names.

**Every request declares the client's API version, and the floor is
enforced before authentication.** `ApiVersionFilter` reads
`Keepclone-Api-Version` and answers **426** to anything below
`keepclone.server.api.min-version` (default 1) — including a request that
declares nothing, which is every build predating the header
([ADR-0029](../../doc/adr/0029-api-version-negotiation.md)). It sits before
`DeviceTokenAuthFilter` so a client too old to be served is told that
instead of being handed a 401 for a token this server was never going to
honour. Two paths are exempt: `/server/info`, which carries the explanation
and must stay reachable by exactly the client that can reach nothing else,
and `/actuator/health`, because a liveness probe is the operator's and not
a client's. The 426 body is the only error carrying more than a code —
`{"error": "api_version_too_old", "api_version", "min_api_version"}` — since
a client cannot act on the floor without knowing what it is.

**The account always comes from the token, never from the request body.**
There is no parameter a client could set to reach another account's data;
isolation is not a filter that could be forgotten but the only way the query
can be written.

**`push` returns the `seq` range it occupied.** Clients use its contiguity
with their own cursor to skip their own writes without the server filtering
by device — see the root architecture doc on echo suppression.

**Reads hand back `client_change_id`.** It is the idempotency key the
pushing device minted, and it comes back on both read paths because clients
name the version an edit was based on by it: without it a device cannot map
a payload's parent onto a version it has actually seen, and every concurrent
edit looks like a fork
([ADR-0027](../../doc/adr/0027-fork-detection-and-resolution.md)). It is a
plaintext column the server already stores and already deduplicates on, so
returning it reveals nothing new. Both paths answer with the same shape on
purpose — a record must apply identically whether it arrived by cursor scan
or by id.

**A push is atomic per record, not per request.** The batch is walked once
in request order — so request order becomes `seq` order exactly — and every
snapshot of a record that has any invalid snapshot in the batch is stepped
over, including the ones that would pass on their own, so a version chain is
never half stored. The answer is a **200** carrying
`rejected: [{client_change_id, field, reason}]`, because part of the request
succeeded and the client holds precisely the rows named
([ADR-0028](../../doc/adr/0028-outbox-gate.md)). `seq_by_client_change_id`,
`first_seq` and `last_seq` describe the stored snapshots only.

**Push is therefore the one endpoint that does not validate at the binding
edge.** `@Valid` can refuse a request or nothing, which is the opposite of
what per-record atomicity needs, so the two snapshot rules — the record-id
shape and the content ceiling — moved into `SyncService`. The constants stay
in `SyncDtos.kt` with the reasoning that argues them, and the service
imports them, so there is one definition rather than two that can drift.

**Both opaque blobs are capped.** `content_json` may be at most **1 MiB**
per snapshot and `material_json` at most **16 KiB** — the first checked in
`SyncService.push` and named in `rejected`, the second by
`jakarta.validation` on its request DTO, which still answers 400 because
key material has no per-record answer to give. The snapshot ceiling is the
one that matters: the log
takes a row per version and caps versions at nothing, so it is what decides
whether an account can use the server as free storage. 1 MiB is roughly 17×
the largest note a client could legitimately send — see
[ADR-0012](../../doc/adr/0012-blind-append-only-log.md) for the arithmetic.
Neither cap looks inside; they bound size and nothing else. Bounding an
*account* rather than a record is a separate, unbuilt concern.

**The purge endpoints are atomic server-side**, so a client crash cannot
leave a half-deleted note, and `snapshots:purge` refuses to delete the
highest `seq` for any record. That rail matters because the list of versions
to delete comes from client-side logic.

**`pull`'s cursor keeps advancing** even when a page comes back empty,
otherwise the only active device on an account would rescan its whole
history forever — but it never advances past a row the same call did not
deliver, which is what the read order above buys.

## What is not built yet

The full list is in the root
[`doc/architecture.md`](../../doc/architecture.md). Backend-specific:

- **Live delivery.** Clients poll every five seconds, so cross-device
  latency is bounded by that. WebSocket/SSE for foregrounded clients and
  FCM/APNs to wake backgrounded ones is the known path; "sync must not
  depend on a persistent connection" is a correctness constraint, not a ban
  on using one when it exists.
- **Multi-user collaboration**, and a hosted multi-tenant mode.

## Conventions

- **Kotlin + Spring Boot 4.1, imperative MVC**, not WebFlux. Expected load
  is one person's devices; reactive complexity would buy nothing.
- **Java 25**, pinned by the Gradle toolchain and downloaded automatically
  by the foojay resolver
  ([ADR-0010](../../doc/adr/0010-toolchains-pinned-in-repo.md)). A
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

## Testing

```shell
./gradlew test                  # unit + Testcontainers integration tests
docker compose up --build -d    # run the stack
python3 tool/smoke_test.py      # end-to-end checks over HTTP
```

`tool/smoke_test.py` is the closest analogue to the client's
`tool/golden_path_check.py`: it drives a real server the way a client would —
two devices under one account, push, cross-device pull, echo suppression,
idempotent replay, cross-account isolation — using only the standard library
so CI needs nothing installed.

The two meet in the middle rather than overlap. This one drives the API with
no client involved; that one drives the client on a device, and enrols it on
*this* server — so a backend has to be up for it to run at all, and between
them the wire is exercised from both ends.

On the client side, `frontend/test/integration/live_backend_sync_test.dart`
runs the *real* client sync stack against this backend and is the only test
that can catch the two sides disagreeing about the wire format. It skips
itself when no backend is reachable.

## A few things that bit us building this

- **Spring Boot 4 split its starters per technology.** `flyway-core` alone
  does not auto-configure Flyway (migrations silently never run, then
  Hibernate fails validation against an empty schema) — it needs
  `spring-boot-starter-flyway`. Likewise MockMvc now comes from
  `spring-boot-starter-webmvc-test`, and `AutoConfigureMockMvc` moved to
  `org.springframework.boot.webmvc.test.autoconfigure`.
- **Boot 4 ships Jackson 3**, so the package root is `tools.jackson`, and
  `JsonNode.asText()` is now `asString()`.
- **Testcontainers 2.0 renamed its artifacts** (`testcontainers-postgresql`,
  not `postgresql`), moved `PostgreSQLContainer` to
  `org.testcontainers.postgresql`, and dropped its generic parameter.
- **`pg_advisory_xact_lock` returns `void`**, which the JDBC driver cannot
  read as a number; the row has to be read untyped.
- **A servlet filter is outside `@RestControllerAdvice`'s reach.** Anything
  it throws unwinds past `DispatcherServlet`, so `ApiExceptionHandler` never
  sees it and the container renders its own error page — a different body
  shape than the whole API otherwise has. `ApiVersionFilter` injects the
  `handlerExceptionResolver` bean and resolves through it, which puts the
  failure back on the ordinary path. The alternative, writing the JSON by
  hand in the filter, gives the client two error shapes to parse.
- **Jackson's `SNAKE_CASE` strategy renames bean properties, not map keys.**
  A handler returning `mapOf("minApiVersion" to 1)` sends camelCase, silently
  breaking the wire convention that every DTO follows. Error bodies carrying
  more than the `error` code are data classes for that reason.
- **pgjdbc will not hand you an `Instant` for a `timestamptz`.** Hibernate
  maps one fine, so entity fields hide this; raw `JdbcClient` code does not.
  Read the column as an `OffsetDateTime` and convert, and bind parameters the
  same way round (`DeviceCursorsRepository`).
- **Cascading validation into a list needs a compiler flag.** Hibernate
  Validator deprecated `@Valid` on the container itself (`HV000271`) in
  favour of the type argument, `List<@Valid SnapshotDto>` — but Kotlin drops
  `TYPE_USE` annotations when writing bytecode unless the build passes
  `-Xemit-jvm-type-annotations`. Without the flag the annotation compiles,
  disappears, and every nested constraint silently stops firing. Push no
  longer uses that form — its snapshot rules are service code now, for the
  reason above — so the trap is only waiting for the next endpoint that
  takes a list of objects. Keep the flag, and keep a test that would notice.
- **Constructor injection in a test class wants `@Autowired` on the
  constructor, not the parameters.** Spring's default
  `TestConstructor.AutowireMode.ANNOTATED` accepts either, but Kotlin 2.3
  warns on the parameter form (`KT-73255`): an annotation on a `val`
  parameter will start applying to the backing field too. `class FooTest
  @Autowired constructor(...)` says the same thing without the ambiguity.
