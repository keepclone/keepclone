# What the server is, and why it is cut this way

## What this is

The sync server for keepclone. It has exactly three jobs:

1. **Storage** — durably keep the snapshots clients push.
2. **Auth and isolation** — know who is asking, and never let one account
   see another's data.
3. **Distribution** — hand a device the snapshots its siblings made.

A *record* is whatever a client puts in it — a note, the account's label set,
its settings. The server cannot tell which
([ADR-0018](../../../doc/adr/0018-records-on-the-wire.md)), and nothing here
should ever be written as though it could.

Everything it does *not* do is as deliberate as what it does. It never
parses note content, never merges documents, never decides what a change
means. Those are client concerns
([ADR-0001](../../../doc/adr/0001-server-never-reads-note-content.md)), and
keeping them there is what makes everything else hang together.

## Slices

**Which slices there are, what each owns and the port every edge goes
through is [the registry](../slices/README.md)** — one directory per
slice, and `cairn arch check` keeps it true. What is worth saying in
prose is why the cut falls where it does.

Cut on one axis — the capability — and each slice holds the tables that
answer for it ([ADR-0025](../../../doc/adr/0025-backend-slices-own-their-tables.md)).
An earlier layout named `account/` and `device/` after tables and `auth/`
after a capability owning none, which produced a package cycle: the
capability had nowhere to put its data access, so it reached into theirs and
they reached back.

The line between `account/` and `auth/` is *the account and what it holds*
against *what may reach it*. That is why `AccountKey` and `Device` sit
together in `auth/` beside the `OpaqueSecrets` that issues both, and why the
URL space says `/auth/keys` and `/auth/devices`.

Where one slice needs something from another it calls a narrow published
class, and the arrow points one way. `auth/` imports no other slice, and
nothing points into `sync/`.

Two of those classes are declared by the slice that *asks* rather than the
one that answers — `account/`'s `SnapshotStorage` and `BlobStorage`,
implemented in `sync/` and `attachment/`. That is what keeping the two rules
above true costs when the question belongs to `account/` and both answers
are elsewhere; the registry records the edge on the implementing side all
the same, and
[ADR-0025](../../../doc/adr/0025-backend-slices-own-their-tables.md)'s
2026-09-10 revision states the one condition that permits it.

`attachment/` is the newest cut and the one that looks closest to a wrong
line: it stores opaque blobs, as `sync/` stores opaque snapshots. It is
separate because the *shape* is different rather than merely bigger — a blob
is immutable, has no versions and nothing to order, its key is its own
content hash, and paging the log by row count with blobs in it would make one
`pull` page hundreds of megabytes
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)).

Inside a slice it is small and layered on purpose: controller → service →
repository, no hexagonal ceremony for an application whose domain logic is
"append a row, read a range". A repository is named after the rows it holds
and a table after the slice that owns them, so the two meet in the middle:
`SnapshotsRepository` is the only way to `sync_snapshots`, and
`DeviceCursorsRepository` the only way to `sync_device_cursors`.

**Two persistence styles, deliberately.** Accounts, keys and devices are
mutable entities with identity, so they use Spring Data JPA. Sync's two tables
and the blob store are read by keyset scan and written with `insert … on
conflict do nothing returning`, `greatest(…)` upserts and a `returning`
delete, which JPA cannot express — so `SnapshotsRepository`,
`DeviceCursorsRepository` and `BlobsRepository` use `JdbcClient` and plain
SQL. Each is used where it is actually the better tool; do not "unify" them.
