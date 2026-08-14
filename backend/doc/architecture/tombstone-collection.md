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
- **No cursors at all means collect nothing.** That is the fail-safe: a
  lookup that goes wrong collects *less*, and a tombstone kept too long costs
  storage while one dropped too early costs a note that comes back from the
  dead.

How long a tombstone can survive at worst is set by the inactivity sign-out
in [`authentication.md`](authentication.md).
