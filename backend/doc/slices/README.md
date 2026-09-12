# How the server is cut

Nine slices, each a directory here holding a `meta.yml` a program reads
and a page a person reads. The format is
[`doc/architecture/slices/schema.yml`](../../../doc/architecture/slices/schema.yml)
at the repository root; `cairn arch check` says whether this registry is
still true, and the pre-commit hook runs it.

What the server *is* — its three jobs, and everything it deliberately does
not do — is [`../architecture/slices.md`](../architecture/slices.md). This
page is the cut.

| Slice | Owns | What it is |
|---|---|---|
| [`app`](app/app.md) | `BackendApplication.kt`, `application*.yml` | the entry point, and the configuration it boots with |
| [`config`](config/config.md) | `config/` | the security chain and the error mapping; composition, no wire contract |
| [`server`](server/server.md) | `server/` | `GET /server/info`, and the API version floor it enforces |
| [`account`](account/account.md) | `account/` | the account and its opaque documents; registration |
| [`auth`](auth/auth.md) | `auth/` | credentials in both forms, and the act of proving one |
| [`sync`](sync/sync.md) | `sync/` | push, pull, purge, the snapshot log and its device cursors |
| [`attachment`](attachment/attachment.md) | `attachment/` | the blob store: an account's attachments, addressed by their own hash |
| [`schema`](schema/schema.md) | `db/migration/` | the Flyway sequence, which owns the database schema |
| [`test-support`](test-support/test-support.md) | `test/…/support/` | the Postgres container, and the client the API tests drive |

Cut on one axis — the capability — and each slice holds the tables that
answer for it
([ADR-0025](../../../doc/adr/0025-backend-slices-own-their-tables.md)).

## The edges

```text
config     ──▶ account, attachment, auth, server   composition root
server     ──▶ account
account    ──▶ auth
sync       ──▶ account, auth
attachment ──▶ account, auth
auth       ──▶ nothing
```

| Edge | Port |
|---|---|
| `config → account` | `KeyMaterialMissingException`, `RegistrationClosedException`, `AccountFullException`, `ACCOUNT_FULL` |
| `config → attachment` | `BlobNotFoundException`, `AccountSeqMovedException`, `dto` codes |
| `config → auth` | `DeviceTokenAuthFilter`, `InvalidApiKeyException` |
| `config → server` | `ApiVersionFilter`, `ApiVersionTooOldException`, `dto.ApiVersionErrorResponse` |
| `server → account` | `RegistrationPolicy` |
| `account → auth` | `AccountKeyService`, `AuthenticatedDevice` |
| `sync → account` | `SnapshotStorage`, `StorageFigures`, `StorageCeiling`, `ACCOUNT_FULL` |
| `sync → auth` | `DeviceDirectory`, `AuthenticatedDevice` |
| `attachment → account` | `AccountSequence`, `BlobStorage`, `StorageFigures`, `StorageCeiling`, `AccountFullException` |
| `attachment → auth` | `AuthenticatedDevice` |

`auth/` imports no other slice, and nothing points into `sync/` — including
`attachment/`, whose table looks adjacent to the log and is reached from
nowhere near it. Each `via` above is one class, because that is what a port
is on this side: a narrow published call, not a package
([ADR-0025](../../../doc/adr/0025-backend-slices-own-their-tables.md)).

**Two of those ports are declared by the consumer.** `SnapshotStorage` and
`BlobStorage` live in `account/` and are implemented in `sync/` and
`attachment/`, which is the reverse of every other row above — elsewhere the
provider publishes the class and the reacher imports it. A quota is a fact
about an account, so `account/` owns the question of what one holds; but it
may not import either slice that holds it. `account → attachment` would
close a cycle against the `attachment → account` row already here, and
`account → sync` would be the first arrow ever pointing into `sync/`.
Declaring the ports on the asking side is what leaves both arrows pointing
at `account/`, and it is
[ADR-0025](../../../doc/adr/0025-backend-slices-own-their-tables.md)'s
2026-09-10 revision. Nothing at a call site says so, which is why it is
here, on both slice pages, and in the KDoc.

**This is more edges than the port table it replaced.** That table listed
four and did not have `config`'s seven, because a table maintained by hand
lists the edges somebody remembered. These were measured, and the check
keeps them honest.

## What this registry cannot see

`cairn arch check` reads every `import` under `src/main` and compares
it against the edges above, so a crossing written as an import cannot drift
unnoticed. Three things are outside what that can see:

- **`sync` writes `accounts.last_seq`** in plain SQL, under the account's
  advisory lock, to allocate a sequence inside push's transaction. It is
  documented on both sides and the reasoning is in
  [`sync/sync.md`](sync/sync.md).
- **`attachment → account` is an edge whose point is a lock**, not a value.
  `AccountSequence.hasAdvancedSince` answers a boolean *and* holds the
  account row against sequence allocation until the caller's transaction
  ends. The import is visible here; that it must stay inside a transaction,
  and that "simplifying" it into a plain read would break a collection rail
  without failing anything, is not. It is on both pages for that reason —
  [`attachment/attachment.md`](attachment/attachment.md) and
  [`account/account.md`](account/account.md).
- **A fully qualified name in a KDoc comment.** The scan reads a line only
  when it begins `import`, so the reference to `…sync.Snapshot` in
  `account/KeyMaterial.kt` and to `…auth.DeviceTokenAuthFilter` in
  `server/ApiVersionFilter.kt` are prose rather than edges. That is
  deliberate: without the anchor each would appear here as a crossing
  nobody wrote.
- **The test root is owned but not governed.** `may_depend_on` covers
  `backend/src/main`; a test constructs what it exercises, and three of them
  reach another slice's internals to arrange a row —
  `sync`'s tests take `auth.DeviceRepository` and `auth.InactiveDeviceSignOut`,
  `auth`'s take `account.RegistrationService`. The reasoning for the
  exemption is in the schema.

Inside a slice it is small and layered on purpose: controller → service →
repository. A repository is named after the rows it holds and a table after
the slice that owns them, so the two meet in the middle —
`SnapshotsRepository` is the only way to `sync_snapshots`.
