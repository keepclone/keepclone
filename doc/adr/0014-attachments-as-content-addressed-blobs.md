---
id: ADR-0014
kind: decision
title: Attachments are content-addressed blobs, not inlined content
area: system
status: accepted
built: full
decided: 2026-08-01
rationale:
  - id: r1
    kind: empirical
    claim: >-
      Inlining multiplies every number in the system by a thousand. A
      metadata write re-uploads the whole note, which is trivial at
      ~1.5 KB and untenable at 2 MB, and retained history would keep
      every version of every blob.
  - id: r2
    kind: logical
    claim: >-
      A snapshot is ordered by `seq` and versioned; an attachment is
      immutable, has no versions and nothing to order, and dedup needs
      the hash as its key. The shape is different, so the table is.
  - id: r3
    kind: logical
    claim: >-
      Hashing the ciphertext rather than the plaintext keeps accounts
      isolated structurally: two accounts encrypting the same image use
      different keys, so there is no shared blob, no cross-account delete
      and no confirmation-of-file oracle.
  - id: r4
    kind: logical
    claim: >-
      Only the client can see which hashes an encrypted document
      references, so the client identifies orphans and the server
      executes without understanding — the same division of labour as
      note deletion.
  - id: r5
    kind: preference
    owner: user
    claim: >-
      Blobs live in Postgres as `bytea`. The self-hosted stack stays one
      container plus a database, and a blob is transactional with its row.
      The costs are accepted rather than unnoticed: the bytes pass through
      JVM heap in both directions, and they grow `pg_dump`.
  - id: r6
    kind: logical
    claim: >-
      A blob upload consumes no `seq`, so an expected-seq check cannot see
      one. Any collection rule that relies on sequence alone has a window
      between a sibling's upload and its push in which a live blob looks
      orphaned.
  - id: r7
    kind: logical
    claim: >-
      A record the device cannot read hides its references. A quarantined
      or held version's hashes are invisible, so a device holding one
      cannot tell an orphan from a blob it simply cannot see.
  - id: r8
    kind: logical
    claim: >-
      Byte counts are not reads. The server can sum stored bytes per
      account and per record without opening anything, but it cannot
      attribute a blob to a note, because that needs the reference set
      only the client can see (r4).
  - id: r9
    kind: preference
    owner: user
    claim: >-
      A queued outbox row is a payload frozen at flush time, so a device
      that attached a blob and detached it again holds a row naming a hash
      its domain tables no longer name. The answer is to abstain from
      proposing while the outbox is non-empty rather than to decode the
      queued payloads into the reference set: the outbox gate is already
      the most intricate seam in the client, and abstaining costs nothing
      because an outbox is empty within seconds of a flush.
alternatives:
  - name: Inlining attachments in content_json
    rejected_because: >-
      Every metadata write would re-upload megabytes, and retained
      history would keep every version of every blob.
  - name: Hashing the plaintext, or convergent encryption
    rejected_because: >-
      It restores cross-account dedup that is worthless for a personal
      notes app, and hands the server a confirmation-of-file oracle.
  - name: Sharing the snapshot table
    rejected_because: >-
      Pull pages by row count, so one page could be hundreds of
      megabytes and a device syncing text would download every voice
      memo.
  - name: Never collecting orphaned blobs
    rejected_because: >-
      Trivially safe until a storage quota exists, and then fatal: an
      account that reaches its ceiling could never get back under it.
  - name: A server-side reference count per blob
    rejected_because: >-
      Counting references means reading `content_json` to find them,
      which ADR-0001 forbids. Recorded so the rejection is on file.
  - name: Making a blob upload consume a `seq`
    rejected_because: >-
      It closes the collection race at its source and breaks two things:
      `pull`'s cursor would chase a head no snapshot row ever reaches, and
      `KeyMaterialService` reads `last_seq > 0` as "this account has
      records", so an upload would make a note-less account look
      populated.
  - name: Reading the queued outbox payloads into the reference set
    rejected_because: >-
      It would close the attach-then-detach hole precisely, at the cost of
      a payload-decoding loop in a fifth place and one more thing the
      outbox gate's reader has to hold in mind. Abstaining while the
      outbox is non-empty is strictly more conservative and costs nothing
      (r9).
  - name: Letting a domain contribute a held version's hashes
    rejected_because: >-
      More precise than rail 2 and in contradiction with it: a version
      this device pulled and could not apply is exactly the record whose
      references it must not claim to know (r7). Abstaining costs seconds.
  - name: Splitting a shared blob's size evenly across the notes holding it
    rejected_because: >-
      Per-note figures would sum to the account total, at the price of
      fractional bytes and a note whose displayed size changes when an
      unrelated note is deleted — which reads as a bug.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0014
revised: [2026-09-10, 2026-09-11, 2026-09-12]
binds:
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - frontend/lib/sync/domain/**
  - doc/architecture/records.md
  - doc/architecture/wire-contract.md
---

# ADR-0014: Attachments are content-addressed blobs, not inlined content

Images and voice recordings are encrypted client-side, uploaded once to
their own endpoint, and referenced from the document by hash. They do not
live inside `content_json`, and they do not share the snapshot table.

Key: `(account_id, ciphertext_hash)`.

## Why not inline them

Inlining multiplies every number in the system by a thousand. Under
[ADR-0011](0011-one-snapshot-per-note.md) a metadata write re-uploads the
whole note, which is trivial at ~1.5 KB and untenable at 2 MB; and full
history ([ADR-0016](0016-snapshot-cadence-and-retention.md)) would retain
every version of every blob. Content-addressing keeps note snapshots in the
low KB permanently, whatever the attachment is.

## Why a separate table

The principle is shared with the snapshot log — an opaque blob the server
never opens — but the shape is not:

- **Different key.** A snapshot is ordered by `seq` and versioned; an
  attachment is immutable, has no versions, and nothing to order.
- **Dedup needs the hash as the key**, so the same image survives fifty
  edits of a note as one stored blob.
- **`pull` would break.** Paging by row count means one page could be
  hundreds of megabytes, and a device syncing text should not download every
  voice memo. Documents reference blobs; clients fetch them lazily.
- **Storage type.** `bytea` or object storage with range requests, not
  base64 in a `text` column at a 33% penalty.

## Hash the ciphertext, not the plaintext

Two accounts encrypting the same image use different keys, so they produce
different ciphertext and different hashes — there is no shared blob and no
cross-account delete. Hashing the plaintext (or convergent encryption) would
restore cross-account dedup that is worthless for a personal notes app,
while handing the server a confirmation-of-file oracle.

Scoping the key by `account_id` makes that isolation structural rather than
a property we are trusting the crypto to provide.

## Where the bytes live

`bytea` in Postgres. The self-hosted stack stays one container plus a
database, `docker compose up` is unchanged, and a blob is transactional
with its row — there is no orphaned file after a crash because there is no
file. Two costs come with that and are accepted rather than unnoticed: the
bytes pass through JVM heap on the way in and on the way out, and they grow
`pg_dump`. Both are bounded by the per-blob cap; neither is survivable for
video, which is not in scope.

A blob directory on disk streams without heap pressure and lets backups
treat the bytes separately. It was not chosen, and the reason is that it
adds a volume to mount, a second thing to back up, and a delete that is no
longer atomic with the row.

## What a note points at

The blob is addressed here. Which note holds it is
[ADR-0034](0034-attachments-are-a-list-on-the-note-record.md): a list on
the note's own record rather than nodes inside its document. That
record's third argument is this one's — collection below reads the
reference set of every note in the account, and it is affordable only
because reading it is a field access.

## Garbage collection

Only the client can see which hashes an encrypted document references (r4),
so the client identifies orphans and asks the server to delete them — the
same division of labour as note deletion
([ADR-0013](0013-deletion-via-tombstone-and-purge.md)): the client decides,
the server executes without understanding.

### Finding an orphan costs no bytes

The mechanism is cheaper than it first looks, which is why no attachment
management screen is needed and why collection runs without the user
knowing:

```text
reference set   every note record the device pulled carries its own
                attachments list. Notes are capped and every device pulls
                every record, so a caught-up device knows the COMPLETE
                reference set having downloaded zero blob bytes.
stored set      the server lists (hash, size) for the account. Listing
                hashes and byte counts reads nothing.
orphans         stored set − reference set
```

Blob *bytes* are fetched lazily — only what something is about to draw. A
device holds the whole reference set while caching almost none of it.

### Five rails, each against its own race

They are not a belt-and-braces set. Each exists because a concrete failure
survived the ones before it, and removing any one reopens a specific way to
delete a live blob. Three run on the device and two on the server.

1. **The device's pull came back empty.** Otherwise its reference set is
   merely local, and a note a sibling wrote is missing from it.
2. **It holds no quarantined or held records.** An unreadable record's
   hashes are invisible and would look orphaned (r7,
   [ADR-0024](0024-unapplicable-records-are-quarantined.md),
   [ADR-0030](0030-versions-arriving-under-a-live-editor.md)). A *trashed*
   note is not this case — it still carries its list, and it is
   restorable.
3. **The proposal names the account `seq` it observed, and the server
   refuses if `accounts.last_seq` has moved since.** This is
   [ADR-0012](0012-blind-append-only-log.md)'s counter used as a
   compare-and-swap, at account scope rather than the per-record scope
   push already uses. It closes the gap between the pull and the proposal
   exactly.
4. **The server refuses a blob younger than a grace window.** Rail 3
   cannot see an upload, because an upload consumes no `seq` (r6). This
   rail is what covers a sibling that has stored a blob and not yet pushed
   the note referencing it.
5. **The device's outbox is empty.** A queued row is a payload frozen at
   flush time, so a device that attached a blob and detached it again holds
   a row naming a hash its domain tables no longer name — and collecting
   that hash would push a reference to a blob no sibling can fetch (r9).
   Reading the queued payloads instead was considered and rejected; the
   alternatives list says why.

The alternatives list also says why making an upload consume a `seq` was
rejected: it would close rail 4's race at source, and break `pull`'s cursor
and the has-records test on the way.

**Rail 1 and rail 3 are the same fact read twice**, which is what makes
rail 3 free to satisfy rather than a second thing to arrange: a pull that
drained left its cursor at the account's high-water mark, and that mark is
`accounts.last_seq`. So the position a drained pull leaves behind is exactly
the one the compare-and-swap is against.

### The rails gate the proposal; the heal does not

A sweep does two things, and only one of them can lose anything:

```text
propose   stored set − reference set, behind all five rails
heal      reference set − stored set, under none of them
```

Re-uploading a blob is never destructive, and the device most likely to be
missing one is the device in an odd state — behind, holding a quarantined
version, or with a full outbox. So the heal runs on every sweep and the
abstentions apply to the proposal alone.

A referenced blob that neither side holds cannot be healed. It is reported
and left: pinning it would leave a pending upload that never drains.

### When it runs

Once per app run, on the first flush whose preconditions hold, and then at
most daily; plus a control on the sync screen that reclaims now. Never on
the five-second flush tick — the listing is the one part of this that grows
with the account, and an orphan costs storage and nothing else, so there is
no hurry.

The sweep sits **after the blob upload and before the push** inside a
flush, which is the one window where both of its facts are true of the
account: after the upload, so a blob just delivered is in the stored set and
the reference set rather than straddling them; before the push, because a
push allocates sequences and would leave the observed position stale against
an account this device itself moved.

A device that can never satisfy a rail — one permanently held outbox row,
say — never proposes, and that is accepted: a sibling with a clean outbox
sweeps for the account, and a single-device account in that state has a
louder problem the same screen reports.

### The residual race heals rather than being prevented

A device that uploads, goes offline for longer than the grace window, and
pushes afterwards finds its blob collected. Preventing that would need an
unbounded window, which is not a window.

Instead the device pins the blobs it attached until the server confirms
them — until that moment it holds the only copy — and re-uploads one the
server no longer has. The cost of the race becomes a round trip instead of
an image.

## What the server may count, and what it may not

A quota needs a number, and byte counts are not reads (r8):

```text
per account, snapshots + blobs   ✓ blind, exact, enforceable
per record (= per note), snapshots only
                                 ✓ blind
per note INCLUDING its blobs     ✗ needs the reference set, which is r4
```

The third is a client-side join and no column may be added to make it a
server one. Dedup makes it ambiguous even on the client: one image in three
notes is one stored blob. It is **charged to every note that references
it**, so a note's figure answers "what does this note hold" and the account
figure answers "what are you storing" — and the two deliberately do not
sum, which the surface rendering them has to say. Splitting evenly and
charging the oldest holder were both rejected; the alternatives list says
why.


## Revisions

- **2026-09-10** — The design was carried through with the maintainer and
  what it settled is recorded here (task `D011`).

  `bytea` is chosen from the two this record originally left open, with
  its costs named. Garbage collection grows from a division of labour into
  the mechanism: the reference set is free to compute, and four rails each
  answer a different way a live blob could be deleted. The rejected
  seq-consuming upload is recorded because it is the obvious fix and it
  breaks `pull`'s cursor.

  The counting boundary is new and follows from r4: the server can sum
  bytes per account and per record, and can never attribute a blob to a
  note. That is what a quota may be enforced on, and what `F027` widens to
  answer.

  Where a note points at a blob moved out to
  [ADR-0034](0034-attachments-are-a-list-on-the-note-record.md), which is
  a different question — answered in the payload rather than on the server
  — and which this record's collection design now rests on.

  `binds` widened to the client's sync domain and to
  `doc/architecture/wire-contract.md`: the rails run on the device, and the
  page describing the wire is normative for them.

  **`built` stays `none`.** Nothing here is implemented. `F068` builds the
  store, `F069` the client pipeline, `F071` the collection — and `F071` is
  what turns this record from a design into a description of what was
  built.

- **2026-09-11** — The collection was built, and this record now describes
  what runs rather than what was designed (task `F071`).

  `built: none` becomes `full`. `F068` shipped the store and the two
  server-side rails, `F069` the client pipeline, `F078` the reference on the
  note's record, and `F071` the sweep that joins them.

  **A fifth rail** is new, and it is the maintainer's call (r9): a queued
  outbox row is a payload frozen at flush time, so it can name a hash the
  domain tables no longer name, and a device with anything in its outbox
  abstains from proposing. Decoding those payloads into the reference set
  was the precise alternative and was rejected — the outbox gate is already
  the most intricate seam in the client, and an outbox is empty within
  seconds of a flush. So "four rails" becomes five, and three of them now
  run on the device.

  **The division between the two halves of a sweep is stated**, because it
  was implicit and reads the wrong way round: the rails gate the *proposal*
  only, and the self-heal runs under every one of them. Re-uploading a blob
  cannot lose anything, and the device most likely to be missing one is the
  device in an odd state.

  **The cadence is recorded** — once per app run, then at most daily, never
  on the five-second tick — together with where in a flush the sweep sits
  and why that is the only window in which both of its facts hold. The
  observation that rail 1 and rail 3 read one fact twice is written down
  because it is what makes rail 3 free rather than a second thing to
  arrange.

  What is *not* revised: the counting boundary stands as it was, and the
  quota it exists for is still `F027`'s.

- **2026-09-12** — The ceiling this record's rejection of "never collecting
  orphaned blobs" rested on exists (task `F035`,
  [ADR-0035](0035-an-accounts-storage-is-bounded.md)), so collection is
  load-bearing rather than tidy: it is how an account at its limit gets
  room back. `blobs:collect` is never refused by the ceiling, and an upload
  of a blob the account already holds is not counted against it. The
  counting boundary is unchanged — the limit is enforced over the per-account
  sum it permits, and nothing attributes a blob to a note.
