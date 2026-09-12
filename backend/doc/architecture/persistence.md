# Persistence

| Table                  | Owner | Purpose |
|------------------------|---|---|
| `accounts`             | `account/` | a random id, the per-account `seq` counter and the account's storage limit; no personal data at all |
| `account_key_material` | `account/` | the account's wrapped keyring, one opaque document per account |
| `account_keys`         | `auth/` | hashed API keys, one-to-many per account |
| `auth_devices`         | `auth/` | one row per installation; hashed bearer token, last seen, which key enrolled it — deliberately no name, and no sync state |
| `sync_snapshots`       | `sync/` | the append-only log: one row per record version, each carrying its own size |
| `sync_device_cursors`  | `sync/` | how far each device has pulled |
| `sync_maintenance`     | `sync/` | one row: where the daily pass last looked for new devices |
| `attachment_blobs`     | `attachment/` | one row per encrypted attachment, keyed by the hash of its own ciphertext — no note id, no reference count, ever |

Migrations are immutable and a change is a new `V<n>__<name>.sql`.

## Nine details that are load-bearing

### Sequence allocation

`seq` comes from a counter column on `accounts`, incremented inside the
account's advisory lock. Not a Postgres sequence: a sequence does not roll
back, so a failed push burns numbers and leaves holes a client cannot
distinguish from a concurrent write. Not `max(seq) + 1` either, which walks
backwards the moment a note is purged and reissues numbers already handed
out.

### The advisory lock makes sequence order equal commit order

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/sync/**
    - backend/src/main/resources/db/migration/**
```

`push` takes `pg_advisory_xact_lock` on the account for that reason. Without
it two concurrent pushes can commit out of order, and a reader that saw the
higher sequence first would advance its cursor past a change it never
received — losing it silently. Contention is a non-issue at one person's
handful of devices, and it buys a cursor that can actually be trusted.

### The order of `pull`'s two reads

`pull` reads the account's high-water mark *before* it reads its page of
rows, and that order is load-bearing. Each statement in a READ COMMITTED
transaction sees its own snapshot, so a push committing between the two
reads has to land on one side or the other. Read the mark last and it counts
that push while the page does not contain it: the returned cursor moves past
a row the caller never received, and because the cursor only goes forward,
no later pull can ask for it again — the change is lost for good. Read the
mark first and it can only be stale, which is safe: sequences are allocated
under push's advisory lock, so a committed mark of `M` means every row up to
`M` is already visible to the query that follows. `pull` deliberately does
not take that lock itself — the early read gives the same guarantee without
blocking every write behind a read that runs every five seconds per device.

### The blob column is `external`, and its size is stored beside it

Ciphertext does not compress, so `attachment_blobs.bytes` on the default
`extended` storage would spend a compression pass on every insert that cannot
win; `set storage external` keeps it out of line and skips the attempt.

`size_bytes` is denormalised for a different reason. Collection lists an
account's whole stored set and a quota sums it, and both want byte counts
rather than bytes — so the listing statement never names `bytes` at all. That
is a property the next reader can check by eye, where `octet_length(bytes)`
is a claim about when Postgres detoasts.

### A snapshot's size is generated, not written

`sync_snapshots.content_bytes` is
`integer generated always as (octet_length(content_json)) stored`, added by
`V3__snapshot_content_bytes.sql`, and
`idx_sync_snapshots_account_record` was recreated there with
`include (content_bytes)` so the sums do not fall back to the heap for a
value that sits on the TOAST-able column they exist to avoid touching.

It is the same denormalisation as `size_bytes` above and deliberately not
the same mechanism. A blob's bytes arrive in one piece and are never
rewritten, so a plain column filled by the insert is a single definition of
the number. The snapshot log is written by a client, a row at a time, for
ever — a plain column there would be a second definition of a number the
value already determines, kept in step by nothing. Postgres maintains this
one, so there is no write path to keep honest, no backfill (the `alter`
computes it for whatever is already stored) and no way for it to drift.
`push` and `appendSnapshot` are untouched, and an insert that named
`content_bytes` would be an error Postgres does not raise until somebody
writes one.

That definition is the **one place** a snapshot's content is measured. No
statement in Kotlin names `content_json` to get a size, which is the same
check-by-eye property `size_bytes` buys for blobs.

Two consequences worth stating. The column is null exactly where
`content_json` is — on a tombstone — so `count(content_bytes)` means
"versions carrying content" without a second predicate, and a record left
holding only a tombstone reads as zero and zero. And whoever first deploys
this should know the `alter` **rewrites the table** and the index is rebuilt:
free today, because nothing is deployed and no instance holds data, and not
a metadata-only step.

### The collection rail is a lock, not a comparison

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/attachment/**
    - backend/src/main/kotlin/com/keepclone/backend/account/AccountSequence.kt
```

A device proposes blobs for collection against the `seq` it observed, and the
server refuses the whole proposal if `accounts.last_seq` has moved
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md),
rail 3). Reading the counter and comparing it is not enough: a push committing
between the answer and the delete lands a note whose references this proposal
never saw, and the blob goes anyway. The read is therefore `select last_seq …
for no key update`, which holds the account row until the collecting
transaction ends.

**`for no key update` and not `for update`, deliberately.** It is the mode
`push`'s own `update accounts set last_seq = …` takes, so the two conflict and
no sequence can be handed out while it is held — and it leaves `for key share`
alone, which is what any insert referencing the account acquires, so an
insert is not queued behind a collection. It is a native query for exactly
this reason: JPA's `PESSIMISTIC_WRITE` can only render `for update`. An
upload of a new blob *does* wait behind a collection, because its storage
check below takes the same lock before the insert.

Nothing fails if someone simplifies it into a plain read. What notices is
`BlobCollectionTest`'s "a push cannot commit while a proposal holds the
account", which is the only test in this repository that would.

### The storage limit is two columns, and checking it takes the row

`accounts.storage_limit_bytes` and `accounts.storage_limit_until`, both
nullable, added by `V4__account_storage_limit.sql`. Null is the ordinary
state: an account with no limit of its own, or one whose `until` has passed,
is held to `keepclone.account.storage.default-bytes`, and that is absent by
default. Nothing in the application writes either column — an operator does
by hand, and a hosted plan will
([ADR-0035](../../../doc/adr/0035-an-accounts-storage-is-bounded.md),
[ADR-0036](../../../doc/adr/0036-a-hosted-plan-is-a-blind-signed-entitlement.md)).
`until` is a point in time rather than a duration, so a limit lapses with no
job to lapse it. A negative limit is refused by a check constraint rather
than read as "unlimited", which is what null already says.

`StorageCeiling` reads the two columns with `select … for no key update` —
the lock the collection rail above argues, for a different race. Two writers
checking the same account each sum the figure without the other's
uncommitted row, so an unlocked check would let both spend the last of the
room; holding the row makes the second wait for the first to commit and then
read a figure that includes it. The figure itself is the two sums
`GET /account/storage` answers, so the check still names neither
`content_json` nor `bytes`.

The lock order stays acyclic. Push holds its advisory lock and takes the row
lock in the check, then again in `nextSeq`; an upload and a collection take
only the row lock. Every path takes the row lock last, and nothing that
holds it waits for the advisory lock. What changed is that a new blob's
upload now waits behind another one and behind a collection — for a lock,
two sums and one insert, since the body has been read before the
transaction opens.

### Idempotency

`(account_id, client_change_id)` is unique, and `client_change_id` is a
client-generated UUID. A push whose response was lost — a phone that dropped
off wifi mid-sync — can be replayed verbatim: the insert becomes a no-op and
the ack is unchanged. Keep both the constraint and `on conflict do nothing
returning`.

### A pull writes its cursor even when it delivers nothing

The empty page is the branch every caught-up device takes, and it is what
creates a device's cursor row in the first place. Until that row exists the
device is invisible to tombstone collection
([`tombstone-collection.md`](tombstone-collection.md)), so skipping the
write on an empty page would let a tombstone be dropped before the device it
was meant for ever asked.
## `pg_advisory_xact_lock` returns `void`

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/sync/**
```

The JDBC driver cannot read that as a number; the row has to be read
untyped.

## pgjdbc will not hand you an `Instant` for a `timestamptz`

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/sync/**
    - backend/src/main/kotlin/com/keepclone/backend/account/**
```

Hibernate maps one fine, so entity fields hide this; raw `JdbcClient` code
does not. Read the column as an `OffsetDateTime` and convert, and bind
parameters the same way round (`DeviceCursorsRepository`).
