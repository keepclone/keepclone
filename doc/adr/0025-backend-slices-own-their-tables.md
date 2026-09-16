---
id: ADR-0025
kind: decision
title: A backend slice owns its tables and is reached by a named call
area: backend
status: accepted
built: full
decided: 2026-08-07
revised: [2026-08-19, 2026-08-20, 2026-09-10, 2026-09-16]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      The packages were cut on two axes at once. `account/` and `device/`
      were named after tables while `auth/` was named after a capability
      and owned no table, so it reached into theirs and the reach went
      both ways — a package cycle, not an accident anyone could tidy away
      locally.
  - id: r2
    kind: logical
    claim: >-
      One axis, the capability: a slice is named for what it does and
      holds the tables that answer for it. A pull cursor living in auth's
      table read as a design mistake when it was really a storage one.
  - id: r3
    kind: logical
    claim: >-
      An orphan cursor and a missing cursor are convergent state, not an
      integrity failure — one pins tombstones a pass longer, the other
      drops one a pass early — so they are reconciled by a sweep rather
      than enforced.
alternatives:
  - name: A foreign key with on delete cascade
    rejected_because: >-
      It puts one slice's behaviour in another slice's migration, where
      it is invisible to every stack trace and to every test that does
      not hit Postgres.
  - name: orphanRemoval on the ORM
    rejected_because: >-
      It would require `Device` to hold an association to sync's entity,
      inverting the very dependency this decision exists to fix.
  - name: A cross-domain event such as DeviceRevoked
    rejected_because: >-
      It makes sync's correctness depend on auth remembering to announce
      things, and gives auth a reason to know sync exists. A sweep that
      self-heals beats a notification that only fires where someone
      published it.
refines: [ADR-0038]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0025
binds:
  - backend/src/main/kotlin/com/keepclone/backend/**
  - backend/doc/architecture/slices.md
detail:
  - backend/doc/architecture.md
---

# ADR-0025: A backend slice owns its tables and is reached by a named call

Every top-level package under `com.keepclone.backend` is a vertical slice:
it owns some tables, serves some routes, and is reached from another slice
only by calling something that slice deliberately published. No slice reads
or writes another's tables — not through an entity, not through a
repository, and not through a foreign key that does the work invisibly.

[ADR-0022](0022-features-are-modules.md) said this was "not the backend's
problem" because Spring wires its own beans. That was true about *wiring*
and wrong about *ownership*, which is what this decision adds.

## What was wrong

The packages were cut on two axes at once. `account/` and `device/` were
named after tables. `auth/` was named after a capability and owned no table
at all — it was use-cases over other packages' entities.

A capability package standing beside entity packages has nowhere to put its
data access, so it reaches into theirs, and the reach goes both ways.
`AuthService` wrote `accounts`, `account_keys` and `devices`; and
`AccountKeyService` imported `auth.OpaqueSecrets` to hash a key. A package
cycle — not an accident anyone could tidy away locally, but the mechanical
consequence of the mixed axis.

Three symptoms shared that root:

- `SyncService` wrote device rows directly — the pull cursor, the liveness
  stamp, and `devices.deleteAll(stale)`. Sync revoked credentials belonging
  to another domain, through the entity, with no contract in between.
- `DeviceTokenAuthFilter`, the authentication mechanism itself, sat in
  `config/` — the composition root — and reached into two feature packages.
- `GET /server/info` was served by the auth controller although it is not an
  auth feature.

And [ADR-0019](0019-api-keys-not-passwords.md)'s central claim — that API
keys and device tokens "are one concept deliberately" — had no structural
home: the issuer, `AccountKey` and `Device` lived in three packages.

## The rule

**One axis: the capability.** A slice is named for what it does, and it
holds the tables that answer for it.

```text
config/    security chain, error mapping -- composition, no wire contract
server/    GET /server/info, aggregating what each domain publishes
account/   the account and its opaque documents; registration
auth/      credentials in both forms, and the act of proving one
sync/      the change log, and its own device cursors
```

The line between `account/` and `auth/` is no longer noun-versus-verb. It is
*the account and what it holds* against *what may reach it*. So `AccountKey`
and `Device` both live in `auth/` next to `OpaqueSecrets` that issues them,
`device/` is gone as a top-level package, and the URL space mirrors the
slices: `/auth/keys` and `/auth/devices`.

**Reached by a named call.** Where one slice genuinely needs something from
another, it calls a published port and the call points one way:

| Edge | Port |
| --- | --- |
| server -> account | `RegistrationPolicy.isOpen()` |
| account -> auth | `AccountKeyService.mint(accountId)` |
| sync -> auth | `DeviceDirectory.existing(deviceRowIds)` |
| sync -> auth | `DeviceDirectory.enrolledSince(instant, after, limit)` |
| sync -> auth | `DeviceDirectory.hasDevices(accountId)` |
| sync -> account | `SnapshotStorage.figuresFor(accountId)` — declared by the consumer, see the 2026-09-10 revision |
| attachment -> account | `BlobStorage.figuresFor(accountId)` — likewise |

`auth/` names no other slice. Nothing points back into `sync/`.

## Consequence one: sync keeps its own cursor

`devices.last_pulled_seq` was sync state living in auth's table, and it read
as a design mistake when it was really a storage mistake. It becomes
`sync_device_cursors`, keyed on the device row id, and sync stops touching
`devices` entirely. Liveness moves the other way: `last_seen_at` is now
written by the token filter, so it reflects any authenticated request rather
than only sync traffic, and signing out an inactive device becomes auth's
job with the rest of credential lifetime.

Sync knows devices exist, because it sequences per device. Auth does not
know sync exists.

## Consequence two: the leftovers are swept, not cascaded

A cursor whose device is gone, and a device with no cursor yet, are both
possible. Neither is an integrity failure: an orphan cursor pins tombstones
that could have been dropped, and a missing cursor lets a tombstone go one
pass early. This is convergent state, not an invariant — so it is reconciled
rather than enforced.

Three mechanisms were considered and rejected:

- **A foreign key with `on delete cascade`.** It puts one slice's behaviour
  in another slice's migration, where it is invisible to every stack trace
  and to every test that does not hit Postgres. Finding it means knowing to
  look in a numbered SQL file.
- **`orphanRemoval` on the ORM.** Worse: it would require `Device` to hold
  an association to sync's entity, inverting the very dependency this
  decision exists to fix.
- **A cross-domain event** (`DeviceRevoked`, `DeviceEnrolled`). It makes
  sync's correctness depend on auth remembering to announce things, and it
  gives auth a reason to know sync exists. A sweep that self-heals beats a
  notification that only fires where someone published it.

So sync's maintenance pass asks, in both directions, and both questions are
bounded and resumable. It pages over its own cursor table asking
`existing(batch)` and drops what auth no longer has; and it asks
`enrolledSince(watermark, after, limit)` for devices that enrolled and then
went quiet, seeding their cursors. Both page on a key that is unique, which
is what "resumable" costs: see the 2026-08-20 revision. Ordinary devices
never need the second one — the first pull seeds its own row, including when
the page comes back empty.

Account deletion, when it is built, is the opposite case: a real invariant
across every slice, with an operation the user is waiting on. That is where
the event bus belongs, and this decision deliberately does not pre-build it.

## Cost accepted

- **`/auth/*` is now a mixed-authentication prefix.** `/auth/enrol` is
  anonymous; `/auth/keys` and `/auth/devices` are not. The chain uses exact
  matchers, so it is safe today, and a later `/auth/**` permitAll would
  silently expose credential management. Tests assert the 401 and say so in
  their names.
- **Two daily passes instead of one.** Sign-out is auth's and collection is
  sync's, so the ordering guarantee `SyncMaintenance` used to make is gone.
  It stops mattering: a late sign-out costs one more pass, and nothing here
  is required for correctness — only for storage.
- **A watermark to keep.** Seeding is `insert ... on conflict do nothing`
  over an overlapping window, so a stale or reset watermark costs a wasted
  query and nothing else. That is the point of it being an optimization.
- **A slice can publish too much.** Nothing stops a port growing into a
  repository with a different name. The table above is the review surface;
  keep it short.

## To change

Moderate. The package layout and the ports are a compile-time concern and
move mechanically. The cursor table is a schema change, and the wire renames
are a coordinated change to the Flutter client and `tool/smoke_test.py` —
both cheap only while this project has no deployed instance to preserve.
Nothing here was written as a migration onto an existing schema: with no data
anywhere, `V1__init.sql` was amended in place, so reversing this means
amending it again rather than reverting a numbered step.

## Revisions

- **2026-09-16** — [ADR-0022](0022-features-are-modules.md) is superseded by
  [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md), and the edge
  moves there: the client counterpart this record mirrors is now the
  core's crates and their domain modules, and the mirroring — a slice owns
  its tables and publishes a port — reads the same against them.

- **2026-08-07** — Names caught up with the decision. `snapshots` was the
  last table not carrying the name of the slice that owns it and became
  `sync_snapshots`; the two plain-SQL classes are now named after the rows
  they hold, `ChangeLogStore` -> `SnapshotsRepository` and `SyncCursorStore`
  -> `DeviceCursorsRepository`. Nothing about ownership, the ports or the
  wire changed. `V1__init.sql` was amended in place, per "To change" above.

- **2026-08-19** — A third `sync -> auth` row, above: `hasDevices(accountId)`
  (task `U003`). Tombstone collection had a state it could not read off its
  own table — an account whose cursor set is empty because no device is left,
  as against one whose cursors are merely wrong — and it now asks the slice
  that owns devices instead of inferring it
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)). Same shape as its
  two siblings: one account the caller already named, a boolean back, no way
  to walk it into a list. Nothing about ownership or the direction of the
  arrow changed, and the "a slice can publish too much" cost above is why the
  row is written here rather than only in the code.

- **2026-08-20** — `enrolledSince` takes a resume id (task `B019`). The row
  above changed shape; the table did not grow.

  "Bounded and resumable" was a property this decision claimed and one of
  its two ports did not have. Seeding paged by `created_at` and resumed from
  the last row it saw, and `created_at` is not unique: a full page whose rows
  all shared one instant left the pass with no legal move — resuming from
  that instant re-reads the same page, resuming after it steps over rows
  never seen — so it stopped, and every later pass stopped in the same place.
  The tail was never seeded.

  The fix is the keyset the sweep already used on its own side:
  `(created_at, device_row_id)`, unique, so there is always a next row. The
  port grows a nullable `afterDeviceRowId` rather than gaining a sibling
  method, because a second row here would be a second way to ask one
  question — and the "keep it short" cost above is about the number of rows,
  not their arity. Null means the first page of a pass, which keeps the
  inclusive lower bound the overlap window needs; only the *tie* is
  exclusive.

  Worth saying plainly, because it is the general lesson and not a detail of
  this port: **a resumable pass has to page on a unique key.** A key that is
  merely usually-distinct gives a loop that usually advances, and the case
  where it does not is invisible until it happens.

- **2026-09-10** — **A port may be declared by the consumer**, where the
  ordinary direction would close a cycle (task `F027`). Two rows above are
  the first: `SnapshotStorage` and `BlobStorage` live in `account/` and are
  implemented in `sync/` and `attachment/`.

  Every port before these was a class the *provider* published and the
  reacher imported — `RegistrationPolicy`, `AccountKeyService`,
  `DeviceDirectory`, `AccountSequence`. That idiom is unchanged as the
  default, and this entry names the one condition that overrides it.

  **The case that forced it.** An account's total storage is a fact about an
  account, so `GET /account/storage` belongs on the slice that *is* the
  account; but the bytes are in two other slices' tables and this decision
  forbids reading them from here. Both ordinary edges were unavailable, for
  two different reasons:

  ```text
  account -> attachment    closes a cycle: attachment -> account exists,
                           for AccountSequence
  account -> sync          the first arrow ever pointing into sync/, which
                           "nothing points back into sync/" above forbids
  ```

  The package cycle is r1's original finding verbatim, and the second would
  cost the property that makes `sync/` the top of the graph. Moving the
  endpoint instead only relocates the problem: on `sync/` it names an
  account question after the wrong slice, and on `server/` it still needs
  the arrow into `sync/`.

  Inverting both ports leaves every arrow pointing at `account/` and nothing
  pointing into `sync/`. The registry records it the same way it records any
  other edge — on the slice that writes the import, which is still the
  implementing side — so `cairn arch check` needs nothing new to see it.

  **The condition, stated so it does not spread.** Declare a port on the
  consumer only when the ordinary direction would close a cycle or violate a
  recorded direction, and the question genuinely belongs to the consumer.
  Convenience is not a reason: an inverted port is harder to read, because
  nothing at the call site says why the interface is where it is. That cost
  is paid in prose — the KDoc on both interfaces, the two slice pages, the
  registry README and this entry — because the failure mode is a later
  reader "tidying" the interface into the slice that implements it, which
  restores the cycle and is caught by nothing but `cairn arch check`.

  **The "a slice can publish too much" cost above now cuts both ways.** A
  declared port can grow as easily as a published one, and `account/` has
  less reason to notice: it is not the slice paying for the implementation.
  Both are one method over one account the caller already named, answering
  a pair of numbers, and the table above is still the review surface.

## Relations

The 2026-09-10 revision is what
[ADR-0016](0016-snapshot-cadence-and-retention.md)'s storage metrics are
built on: that record decides the figures exist and this one decides where
the question may live.
