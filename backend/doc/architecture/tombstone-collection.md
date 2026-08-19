# Tombstone collection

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
([ADR-0025](../../../doc/adr/0025-backend-slices-own-their-tables.md)).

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
- **No cursors at all is two states, and auth says which.** An account can
  hold no cursor because its last device was signed out — then there is
  nobody left to deliver to, every tombstone has been delivered everywhere it
  was ever going, and they go. Or because this table has not caught up: a
  device that enrolled between this pass's seed step and its collect step
  holds no cursor yet, and a sweep that overreached would leave none either.
  Then nothing is collected.
  `DeviceDirectory.hasDevices(accountId)` is what tells them apart, and the
  fail-safe hangs on the two sources *disagreeing* rather than on the absence
  — a lookup that goes wrong must collect *less*, because a tombstone kept
  too long costs storage while one dropped too early costs a note that comes
  back from the dead.

  Collecting on a deviceless account is safe because a device can only arrive
  at one by enrolling, and enrolment already handles a tombstone collected
  while it was away — it re-reads the log from the start and finds deletions
  by absence
  ([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)).
  Only tombstones go; the account's live snapshots wait for the recovery kit.

## A resumable pass has to page on a unique key

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/sync/DeviceCursor*.kt
    - backend/src/main/kotlin/com/keepclone/backend/auth/DeviceDirectory.kt
```

Seeding pages by enrolment time, and until 2026-08-20 it resumed from that
time alone. `created_at` is not unique, so a full page whose rows all shared
one instant left the pass with no legal move: resuming from that instant
re-reads the same page, and resuming after it steps over rows never seen. It
returned — and every later pass returned in the same place, so the tail of
that page was never seeded at all.

Both halves of the reconciliation now page on a key that is unique:
`(created_at, device_row_id)` here, the device row id alone in the sweep.
The general form is worth carrying to the next pass somebody writes here:
**a key that is merely usually-distinct gives a loop that usually advances**,
and the case where it does not is invisible until it happens.

How long a tombstone can survive at worst is set by the inactivity sign-out
in [`authentication.md`](authentication.md). That ceiling is real for an
account that runs out of devices too: the sign-out no longer leaves its
tombstones stranded behind a cursor set nothing can advance.
