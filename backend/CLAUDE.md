---
applyTo: "backend/**"
---

# Backend rules

Applies to everything under `backend/`. General rules for the repo are in the
root `CLAUDE.md`; settled cross-cutting decisions are in `doc/adr/` at the
repo root.

**Read `doc/architecture.md` at the repo root before changing anything in
`sync/`.** That is where the sync model is described — it spans both sides
of the wire, so it is documented once, there, not here. It has properties
that are easy to break by accident and hard to notice: a blind server, a
totally-ordered log, idempotent pushes. This file and
`backend/doc/architecture.md` cover only what is local to the backend.

Kotlin + Spring Boot 4.1 (imperative MVC, *not* WebFlux), Postgres, Java 25.

## Commands

```bash
./gradlew test                       # unit + Testcontainers integration tests
./gradlew bootRun --args='--spring.profiles.active=local'
docker compose up --build -d         # full stack on :8080
python3 tool/smoke_test.py           # end-to-end checks over HTTP
```

`./gradlew test` needs a running Docker daemon (Testcontainers). The build
downloads and pins JDK 25 itself via the Gradle toolchain, so any JDK 17+ is
enough to launch Gradle — do not add a system JDK requirement.

## The rules that matter most here

- **The server never reads note content.** `content_json` is an opaque
  string: never parse, validate, transform, index, or log it. This is what
  keeps end-to-end encryption possible, and it is the single easiest
  thing to break without noticing. If a feature seems to need the plaintext,
  that feature belongs on the client (ADR-0001).
- **Store only what the server must know.** No device id, no client
  timestamps, no change-type discriminator on a log row. Before adding a
  column, name what breaks without it (ADR-0012).
- **The account comes from the authenticated principal, never from a
  request body.** Take it from `AuthenticatedDevice`. Every query filters by
  `account_id`. Isolation must not be a filter someone can forget.
- **The snapshot log is append-only, with one exception.** Never update a row,
  and never delete *part* of a note's history as a side effect of ordinary
  work. Deleting rows is legitimate only through the two explicit purge
  endpoints, which are atomic server-side (ADR-0013, ADR-0016).
- **`snapshots:purge` must refuse to delete the highest `seq` for a note.**
  The purge list comes from client-side logic; this rail is what stops a
  buggy client from deleting a note's only remaining content.
- **The same division of labour governs attachments, with two rails here.**
  Which blobs are unreferenced is decided on the device -- only a client can
  read the documents that reference them -- and this side refuses a proposal
  whose `observed_seq` the account has moved past, and any blob younger than
  the grace window. The first is a *locking* read of the account row, not a
  comparison; `backend/doc/architecture/persistence.md` says why (ADR-0014).
- **Never add a column that attributes a blob to a note.** Not a record id,
  not a reference count, not a device id. The server may sum bytes per
  account and per record, and may never say what a note holds *including* its
  blobs -- that needs the reference set only the client can see (ADR-0014 r4,
  r8).
- **`seq` comes from the account's counter under the advisory lock** — never
  from a Postgres sequence (it does not roll back) and never from
  `max(seq) + 1` (it walks backwards after a purge and reissues numbers).
- **Pushes must stay idempotent.** The `(account_id, client_change_id)`
  unique constraint plus `on conflict do nothing returning` is what makes a
  retried push safe; keep both. `client_change_id` is a client-generated
  UUID, which is why it needs no device qualifier.
- **`push` must return the `seq` range it occupied.** Clients use its
  contiguity with their cursor to skip their own writes; without it they
  cannot tell a concurrent write from a rolled-back one.
- **`pull`'s cursor must keep advancing** even when a page comes back empty.

## Conventions

- **Package by capability** (`config/`, `server/`, `account/`, `auth/`,
  `sync/`, `attachment/`), controller -> service -> repository. No extra
  abstraction layers: this application appends rows and reads ranges.
- **A repository is named after the rows it holds**, and the table after the
  slice that owns them: `sync_snapshots` is reached through
  `SnapshotsRepository`, `sync_device_cursors` through
  `DeviceCursorsRepository`.
- **A slice owns its tables and is reached by a named call** (ADR-0025).
  Never read or write another slice's table — not through its entity, not
  through its repository, and not through a foreign key that does it
  invisibly. Where one slice genuinely needs something, add a narrow class
  that states the one question (`RegistrationPolicy`, `DeviceDirectory`) and
  keep the arrow pointing one way. `auth/` imports no other slice; keep it
  that way.
- **Between slices, reconcile rather than notify.** Sync's cursors and
  auth's devices drift apart by design, and a daily sweep that asks fixes it.
  Add a cross-domain event only for a real invariant with a user waiting on
  it — account deletion, when it exists.
- **Flyway owns the schema.** Hibernate is `validate` and may never alter
  it. Migrations are immutable once merged — add `V<n>__<name>.sql`, never
  edit an applied one.
- **JPA for entities with mutable identity** (accounts, keys, devices).
  **`JdbcClient` and plain SQL for `sync_snapshots`, `sync_device_cursors`
  and `attachment_blobs`**, which need `insert ... on conflict do nothing
  returning`, `greatest(...)` upserts, keyset scans and a `returning` delete
  that JPA cannot express. Do not "unify" these; each is used where it fits.
  The one native query outside them is `AccountRepository.lockAndReadLastSeq`,
  because JPA's `PESSIMISTIC_WRITE` can only render `for update` and the lock
  mode there is the point.
- **DTOs are Kotlin data classes with camelCase properties.** The wire
  format is snake_case, handled globally by
  `spring.jackson.property-naming-strategy` — do not annotate per field.
- **Validate at the edge** with `jakarta.validation` annotations on request
  DTOs, and map failures in `ApiExceptionHandler` to the
  `{"error": "..."}` shape the client parses. Constraints carry an explicit
  `@field:` target, and cascading into a list goes on the type argument
  (`List<@Valid SnapshotDto>`) — both forms are load-bearing, and getting
  them wrong disables the check rather than failing the build.
- **KDoc (`/** ... */`), not `///`.** Document why, per the root rules.
- Configuration goes in `application.yml` with a `keepclone.*` prefix and a
  typed `@ConfigurationProperties` class — not hardcoded constants.

## Testing

- **Testcontainers against real Postgres**, never an in-memory substitute:
  the behavior worth testing (`on conflict`, a shared sequence, advisory
  locks) is Postgres behavior.
- **Drive the HTTP API**, not services directly, so tests exercise the real
  wire contract including JSON naming. `ApiTestClient` is the helper for it.
- **Add a `tool/smoke_test.py` check for any new endpoint or guarantee.** It
  is stdlib-only on purpose so CI and a fresh self-hosted box can run it
  without installing anything.
- Anything touching sync semantics needs a test for the sibling-device path,
  not just the happy local path.

## Things that will trip you up

Spring Boot 4 split its starters per technology, ships Jackson 3
(`tools.jackson`, `asText()` is now `asString()`), and moved MockMvc's
autoconfiguration. Testcontainers 2.0 renamed its artifacts. All three are
written up with their symptoms in `backend/doc/architecture/conventions.md`;
the rest sit on the page their subject is on, and
`cairn context <path>` lists the ones aimed at the file you are about to
change. Ask it before debugging a dependency or import that looks like it
should obviously work.
