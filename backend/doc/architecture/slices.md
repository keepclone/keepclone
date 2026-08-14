# What the server is, and how it is cut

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

```
com.keepclone.backend
  config/     security chain, error mapping — composition, no wire contract
  server/     GET /server/info and the API version floor it enforces
  account/    the account and its opaque documents; registration
  auth/       credentials in both forms, and the act of proving one
  sync/       push, pull, purge, the snapshot log, and its own device cursors
```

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
