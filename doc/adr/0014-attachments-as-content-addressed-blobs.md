---
id: ADR-0014
kind: decision
title: Attachments are content-addressed blobs, each belonging to one note
area: system
status: accepted
built: full
decided: 2026-08-01
revised: [2026-09-13, 2026-09-14, 2026-10-07, 2026-10-10, 2026-10-18]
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
      immutable, has no versions and nothing to order. The shape is
      different, so the table is.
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
      Only the client can read which blobs a note names, so deleting a blob
      is the client's act and the server carries it out without
      understanding it — the same division of labour note deletion has.
  - id: r5
    kind: preference
    owner: user
    claim: >-
      Blobs live in Postgres as `bytea`. The self-hosted stack stays one
      container plus a database, and a blob is transactional with its row.
      The costs are accepted rather than unnoticed: the bytes pass through
      JVM heap in both directions, and they grow `pg_dump`.
  - id: r8
    kind: logical
    claim: >-
      Byte counts are not reads. The server can sum stored bytes per
      account and per record without opening anything, but it cannot
      attribute a blob to a note, because that needs the note's attachment
      list, which only the client can read (r4).
  - id: r10
    kind: preference
    owner: user
    claim: >-
      An attachment belongs to exactly one note. What sharing one blob
      between notes saves is rarely spent in a notes app, and what it costs
      is paid every time: deleting a picture from one note becomes a
      question about every other note, and what a note uses stops adding up
      to what the account stores.
  - id: r11
    kind: logical
    claim: >-
      Deleting is an act, not an inference. When the device that removes
      a picture, or forgets a note, says which blobs go, nothing has to
      work out later that no note names them, and there is no race between
      a sibling's upload and a proposal to guard against.
  - id: r12
    kind: logical
    claim: >-
      A deleted address stays refused. The only bytes that can arrive at it
      are the deleted ones, from a device that has not yet heard of the
      delete, and accepting them would bring back storage the user freed.
  - id: r13
    kind: preference
    owner: user
    claim: >-
      Every device keeps a full copy of the account's attachments, fetched
      after the notes and behind recent work. In an offline-first app a
      picture this device never displayed should still be there offline,
      and a full copy is what a local backup or a restore starts from. The
      web client fetches on demand, because browser storage is bounded and
      evictable.
  - id: r14
    kind: preference
    owner: user
    claim: >-
      A note does not wait for its attachments. A note is kilobytes and a
      picture megabytes; holding the note until its bytes are stored turns
      every attachment problem — offline, too large, a full account — into
      a note that does not sync, which is the wrong thing for the user to
      lose.
  - id: r15
    kind: logical
    claim: >-
      Attachment transfers run outside the record flush. A 10 MiB transfer
      inside the five-second flush would delay every edit queued behind it,
      and the two have nothing to order between them once a note no longer
      waits for its bytes.
  - id: r16
    kind: logical
    claim: >-
      An upload's answer has one reading, whoever carried the bytes. The
      core decides what is owed, when it goes again and what each answer
      does to the picture and the account; a shell that carries an upload
      brings the answer back unread. Two readings would be two rules to
      keep in step on every platform.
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
  - name: Deduplicating the same bytes attached twice
    rejected_because: >-
      A device-local hash of the plaintext would make one picture on two
      notes one blob and one upload. It saves storage in a case that is rare
      in a notes app and costs more than it saves: deleting a picture from
      one note becomes a question about every note holding it, a note's size
      no longer adds up to what the account stores, and deciding when a
      shared blob is finally unused needs an account-wide sweep — the most
      intricate code the client would have (r10).
  - name: Collecting orphaned blobs by inference
    rejected_because: >-
      A periodic sweep subtracting what the notes name from what the account
      stores needs a guard against every way a live blob can look orphaned:
      a device that is behind, a record it cannot read, a sibling writing in
      the gap, an upload not yet named, a queued edit naming a hash the
      tables no longer name. The last guard keeps it from running while
      anything waits to be sent — which is always the case on an account
      that is full, exactly when the space is needed. Explicit deletion
      creates no orphan to find (r11).
  - name: Never deleting blobs
    rejected_because: >-
      Trivially safe until a storage ceiling exists, and then fatal: an
      account at its limit could never get back under it.
  - name: A server-side reference count per blob
    rejected_because: >-
      Counting references means reading `content_json` to find them,
      which ADR-0001 forbids.
  - name: Sharing a blob between a note and its copy
    rejected_because: >-
      It saves one upload and brings back the question dedupe raises:
      deleting the copy, or letting it expire in the trash, would delete the
      original's picture.
  - name: Copying a blob on the server
    rejected_because: >-
      No transfer, but the address is the hash of the bytes, so a copy needs
      a re-wrapped header the server cannot write — a new call, and a header
      fetch before it, for a case as rare as a conflict.
  - name: Sealing every picture of a copy again
    rejected_because: >-
      The blob of a picture only the local edit named — often uploaded by
      the time the fork is found — would be named by no note, and once
      deleting is explicit nothing finds it (r11). It also costs a second
      seal and upload of up to 10 MiB for a picture nothing else holds.
  - name: Sealing the kept version again in conflict review
    rejected_because: >-
      A device without the bytes would take the pictures off the note the
      user kept, and the trashed copy's blobs would go when its time in the
      trash ran out. Moving the addresses needs neither bytes nor a session.
  - name: Downloading a picture the copy has no bytes for
    rejected_because: >-
      A copy is made inside the record flush, so the download is a transfer
      every queued edit waits behind (r15); one that fails either holds up
      the user's text or loses the picture anyway.
  - name: A copy that waits for its bytes
    rejected_because: >-
      It hides the user's text behind the pictures, which is the coupling
      r14 removes from notes.
  - name: Showing an attachment as removed
    rejected_because: >-
      A device that has not pulled the edit shows what it holds, and one
      that asks for bytes already deleted simply does not draw them.
      "Removed" is nothing the user did on this device and nothing they need
      to read.
  - name: Holding a note until its attachments are stored
    rejected_because: >-
      It keeps a sibling from receiving a note whose pictures it cannot draw
      yet, and every attachment problem then stops the note from syncing
      (r14). A reserved space that fills in when the bytes arrive costs less.
  - name: Fetching bytes only when something is about to draw them
    rejected_because: >-
      It keeps a phone's storage down and leaves a picture this device never
      displayed unavailable offline, which an offline-first app should not
      do (r13). The web client keeps it, for the reason r13 gives.
  - name: A shell that reads an upload's answer itself
    rejected_because: >-
      Which answer is a success, a retry, a mark or the account's state is
      a rule, and a shell carrying it would hold a second copy of the
      reading the core's own uploads use (r16).
  - name: Storing which uploads are out with the shell
    rejected_because: >-
      What is out is a fact about one process and its shell, and the
      shell's report after each start says it again. A stored flag would
      need a migration and could outlive the shell that held the order.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0014
binds:
  - backend/src/main/kotlin/com/keepclone/backend/attachment/**
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - core/crates/keepclone-crypto/src/blob_envelope.rs
  - core/crates/keepclone-sync/src/blobs.rs
  - core/crates/keepclone-sync/src/transfer.rs
  - core/crates/keepclone-sync/src/orders.rs
  - core/crates/keepclone-sync/src/fork.rs
  - core/crates/keepclone-core/src/account/attachments.rs
  - core/crates/keepclone-core/src/application/orders.rs
  - core/doc/architecture/attachments.md
  - doc/architecture/records.md
  - doc/architecture/wire-contract.md
---

# ADR-0014: Attachments are content-addressed blobs, each belonging to one note

Images and voice recordings are encrypted on the device, uploaded to an
endpoint of their own, and named by the note they belong to. They do not
live inside `content_json`, and they do not share the snapshot table. An
attachment belongs to exactly one note: deleting it from the note deletes
it, and deleting the note deletes all of them.

Key: `(account_id, ciphertext_hash)`.

## What is decided

**1. A blob beside the log, not inside a snapshot.** Inlining would make a
metadata write re-upload megabytes, and retained history would keep every
version of every picture (r1). Snapshots stay in the low kilobytes whatever
a note carries.

The table is separate because the shape is (r2): a snapshot is ordered and
versioned, an attachment is immutable. `pull` pages by row count, so a
shared table would make one page hundreds of megabytes. The bytes are
`bytea` or object storage, not base64 in a `text` column at a 33% penalty.

**2. The address is the hash of the ciphertext** (r3). Two accounts
encrypting the same image use different keys, produce different bytes and
share nothing. Scoping the key by `account_id` makes that isolation
structural rather than something the crypto is trusted to provide. The
address is also the integrity check: bytes that do not hash to the address
they were asked for are refused.

**3. The bytes live in Postgres as `bytea`** (r5). The self-hosted stack
stays one container plus a database, `docker compose up` is unchanged, and
a blob is transactional with its row. The bytes pass through JVM heap in
both directions and grow `pg_dump`; both are bounded by the per-blob cap,
and neither would survive video, which is not in scope. A blob directory on
disk would stream without heap pressure, and was not chosen: a volume to
mount, a second thing to back up, and a delete no longer atomic with the
row.

**4. One attachment, one note** (r10). The same picture attached to two
notes is two blobs, sealed separately under two content keys. A note made
out of another note's content never names an address a note that stays
still names:

```text
a conflict copy, or the copy a released held version makes
  a picture the note that stays names    sealed again: both notes keep it
  a picture only this device's edit      the copy takes the address: nothing
  named                                  else names it
a note restored after the account deleted it
  every picture                          sealed again: the deleted note's
                                         blobs go with it
a version kept from conflict review
  every picture                          moves to the kept note, and the
                                         trashed copy names none; nothing is
                                         sealed, and a copy taken back out of
                                         the trash has no pictures
```

**Sealed again from bytes this device already holds, and nowhere else.** A
copy is made inside the record flush, and a download there is the transfer
r15 takes out of it. A picture this device cannot seal — no bytes, bytes it
cannot open, nobody signed in — is left off the copy, and the copy is still
made: the picture is still on the note that stays.

A copy's pictures are decided before the copy is written.

**5. Deleting is explicit** (r4, r11). Two acts delete blobs, and nothing
else does:

```text
a local write drops an   the write takes an entry off a note's list and does
entry                    not move it to another note. Removing a picture is
                         one: it asks first ("Delete this image?"), with no
                         undo. Keep mine is another: a picture only the
                         original had drops off it and goes nowhere
a note leaving a device  delete forever, the trash window expiring, a
                         tombstone pulled: the blobs the note names go
```

Either way the blob goes on the server and on this device. **Applying a
version from the account deletes nothing on the server**, releasing a held
one included: the device whose act removed the picture owes its delete.
The bytes such a device holds leave it when the full copy frees what no note
names (§8), which sends nothing and is not a third act (maintainer,
2026-09-14). An address is moved rather than dropped when another note names
it at the end of the same write.

A delete is idempotent, so every device that forgets a note may send the
same deletes. The server deletes the bytes and keeps a **marker of no size**
at the address: an upload to it is refused (r12), a download answers
"deleted" rather than "not found", and it counts nothing towards the
account's storage. A delete is never refused by the storage ceiling
([ADR-0035](0035-an-accounts-storage-is-bounded.md)).

```text
DELETE /attachment/blobs/{hash}   204 for a stored blob, a marker, or an
                                  address never stored, which gets a marker
GET    on a marker                410 blob_deleted   (never stored: 404)
PUT    on a marker                410 blob_deleted, nothing stored
```

**Deletes go before anything else that is sent.** On an account at its
limit, pushing the edit that removed a picture adds a version, and that
version is refused until the room is free — so a device that has queued a
delete sends it before it pushes.

**6. A note does not wait for its attachments** (r14). A note is pushed as
soon as it is written, and a sibling that receives it before the bytes
draws the space the record's dimensions reserve
([ADR-0034](0034-attachments-are-a-list-on-the-note-record.md)) until they
arrive. A device only uploads a blob some note still names.

Since a note can arrive before its bytes, **an address the account holds
nothing at yet is "not yet", never "gone"**: it draws the reserved space,
and the device asks for it again on its transfers, waiting longer each time
up to a few minutes, and at once when the user asks to sync. An upload
carries no sequence to wait for, so there is nothing to wait on but time.
Once the bytes arrive, the picture fills the space it already had.

An upload the account refuses as deleted is not a failure either: another
device removed the picture while this one still owed its bytes. The debt
goes, the address is remembered as deleted, and the bytes stay until the edit
that removed the picture arrives, when the full copy frees them (§8;
maintainer, 2026-09-14).

**7. Attachments move beside the record flush** (r15), not inside it:

```text
record flush (every 5 s)        attachment transfers (the same tick)
  deletes   (room first)          uploads    (the only copy is here)
  pull newest changes             downloads  (what is wanted; §8 widens
  push own edits                              it to every picture)
  purge
```

**Deletes stay in the record flush** (maintainer, 2026-09-14). §5 sends them
before anything else, and two loops side by side cannot keep that order
against the push: a delete has no body and its place before the push is what
frees the room on a full account, while an upload is large and its order
against the push no longer matters. Each loop has its own guard, so a tick
during a long upload still pushes the edit made meanwhile. Leaving the
foreground starts no transfer and waits for none — its window is for the
edit, and an upload the platform cuts off goes again at the next launch — and
signing out stops a transfer rather than waiting for it.

**An upload's bytes are carried by the core or by the shell, and every
rule stays the core's** (r16; RFC011 d). Which of the two is the *mover*,
chosen once when a shell starts the core:

```text
the core's own mover   a transfer pass sends each upload through the core's
                       HTTP client, as above
the shell's mover      the core hands each owed picture to the shell as an
                       order: the request exactly as the core would send
                       it, its body in a file the core writes. The shell
                       sends it, follows no redirect, retries nothing, and
                       brings the answer back unread; the core reads it as
                       it reads its own. A pass then frees and downloads
                       and sends no upload
```

Under the shell's mover an order goes out at three points: when a pass
starts, when a picture is attached, and at the shell's report after each
start, whether or not the app is in front. None goes out while the account
is full or stopped, and none before that report. What is out is known only
to this process and its shell; nothing about it is stored, and the report
says it again. Leaving the foreground cancels no order. A picture taken off
its note, a full account, a 401 or 426, and signing out each cancel the
orders they concern and remove their files, signing out before the tables
are emptied. A failure an upload met stays in the status until that
picture's next answer, or until it is owed no more, as it does when the
core's own next pass would send it again. Whether a shell's mover goes on
after the app has left the screen is
[ADR-0021](0021-foreground-sync-and-best-effort-delivery.md)'s question;
this record says only that every rule an upload follows is the core's
whichever carries it.

**8. Every device keeps a full copy** (r13). On a first sync the notes come
first and the attachments follow; afterwards every picture a sibling adds is
downloaded without anything having to draw it. The web client fetches on
demand instead. What is downloaded widens from the addresses a drawing asked
for and did not get (§6) to every picture a note names, so the same loop
carries both.

**The copy follows the notes both ways** (maintainer, 2026-09-14). A picture
is named by a note, trashed notes included, or by a version held for a note
somebody is typing into. What is named and not held is downloaded once this
session's pull has reached the end of the account's log, the most recently
updated note's first, taking turns with anything being uploaded, behind
anything a drawing is waiting on. Under the shell's mover (§7) the uploads
are out with the shell, so a pass downloads beside them without turns.
What no note names any more leaves the device, unless it is waiting to
upload: a free sends nothing, so a wrong one
costs a download and never a picture. Bytes that hash to their address are
kept whether or not a key on this device opens them. The web client frees
too, and does not widen what it downloads.

## What a device draws

```text
this device holds the bytes          the picture, until the edit that
                                     removed it arrives
the bytes are on their way           the reserved space
the account holds nothing there yet  the reserved space, asked for again,
                                     and the picture once it arrives
the account says "deleted"           nothing — the tile is not drawn
no key on this device opens them     the reserved space
the bytes are not the picture's      a broken glyph
                                     (mobile/doc/architecture/pictures.md)
```

On the device that attached a picture, its tile carries a small mark while
the server does not have the bytes, and loses it once the server confirms.
Nothing in a note, a card or the editor says that a picture was removed.

## What the server may count, and what it may not

A ceiling needs a number, and byte counts are not reads (r8):

```text
per account, snapshots + blobs   ✓ blind, exact, enforceable
per record (= per note), snapshots only
                                 ✓ blind
per note INCLUDING its blobs     ✗ needs the note's attachment list (r4)
```

The third is a client-side join, and no column may be added to make it a
server one. Because an attachment belongs to one note, the join is exact: a
note's current version, its history and its attachments add up to what it
costs, and the notes together add up to what the account stores.

## Cost accepted

- **The same picture twice is stored twice.** Accepted as rare; storage can
  be optimised the day it is measured to matter.
- **A copy costs a seal and an upload** of each picture the note that stays
  still names, and goes without one this device holds no bytes or no key
  for; whatever then takes that picture off the note that stays, a delete
  forever among them, deletes it. Accepted as rare (the maintainer,
  2026-09-23).
- **Deletion is final.** An older version of a note that named a deleted
  picture comes back without it.
- **Every phone holds the whole account's attachments.** A per-device
  setting to hold only what is opened, and downloading only on Wi-Fi, are
  later work.
- **The server sees timing.** A delete arriving beside a note's purge ties
  the two together in time, as an upload arriving beside the push that names
  it always has. What the server stores still attributes no blob to a note.
- **A card can change its height once**: on a device that never fetched a
  picture's bytes and learns they are deleted before the edit arrives, the
  collage is packed again without the picture.
- **A deleted address keeps its marker.** Nothing bounds how many markers
  an account can accumulate except the reverse proxy's request rate.
- **Nothing finds an orphan.** A blob on the account that no note names —
  which only a bug can leave behind — stays until something deletes it
  explicitly. A picture this device sealed and never put on a note, because
  the process ended in between, is never uploaded and is dropped from the
  device at the next launch.
- **A picture whose uploading device is lost is a grey box for good.** The
  note reached the other devices before the bytes did; they keep asking, a
  few minutes apart, while the app is open.

## Relations

Where a note names its attachments is
[ADR-0034](0034-attachments-are-a-list-on-the-note-record.md). The ceiling
that makes deletion load-bearing is
[ADR-0035](0035-an-accounts-storage-is-bounded.md), and a note leaving a
device is [ADR-0013](0013-deletion-via-tombstone-and-purge.md)'s deletion.
The division of labour — the client decides, the server executes blind —
is [ADR-0001](0001-server-never-reads-note-content.md)'s.

## Revisions

- **2026-10-07** — **A note deleted here owes its pictures' deletes once
  its record's delete is accepted** (`B182`), not when it leaves the
  device: the server may refuse that delete, and the note has to come
  back with its pictures. Until then the deletes are kept and not sent,
  and a picture whose only copy is here keeps its bytes (§8's free
  counts a kept delete as owed). A note whose tombstone is pulled owes
  them at once, as before: the account has already taken that delete.
  §5's order — deletes before anything else sent — holds for every
  delete that is owed.
- **2026-10-07** — **A picture's delete waits on every note deleted here
  that named it** (`B206`), also while another note still names it. §4
  holds on the device that writes a note, not on every device that reads
  it: a device holding the note's half of another device's
  keep-the-copy before the copy's half reaches the account has two notes
  naming one address for a while. Deleted forever one after the other,
  the first names nothing once deleted; a wait on the second alone let
  the second's taken delete remove the picture the first then came back
  showing, and the marker (§5) keeps it gone for good. So no delete of
  the address is sent while any such note's own delete is unanswered,
  whichever act owed it, and a note that comes back takes the address's
  delete back.
- **2026-10-10** — **Uploads and downloads take turns** (`B165`). §8 put
  every download behind anything being uploaded, so a device with a
  backlog of its own, or one upload that fails on every pass, brought
  down no picture another device stored: a grey box in the note, for
  minutes or for good. A transfer pass now starts with an upload and
  then alternates while both are owed; an upload that fails for the
  route or the server ends that pass's uploads and not its downloads.
  The only copy still goes first in every pass.
- **2026-10-18** — **A shell may carry an upload's bytes** (`F156`,
  RFC011 d; RFC028 h1, RFC029 c). A phone's platform can keep an upload
  going after the app has left the screen, and the core's own client
  cannot, so §7 names two movers: the core's own, and the shell's, to
  which the core hands each owed picture as an order and from which it
  takes the answer, read as it reads its own (r16). A failure an upload
  met stays in the status while its picture is owed, as the core's own
  next pass would meet it again. §8's downloads run
  beside the shell's uploads without turns. The mover follows no
  redirect (RFC028), and an order carries the device token in memory
  only (RFC029 c). Which shell uses the shell's mover, and whether it
  runs after the app is left, are the shell's pages and ADR-0021.
