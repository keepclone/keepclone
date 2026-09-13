# Attachments, simplified: one note, explicit deletes, a full copy

- **Area**: system
- **Date**: 2026-09-13
- **Occasion**: preparing `F077` (a refused attachment, a full account),
  whose first pass came back with five forks about hold reasons and the
  outbox gate

## The question

`F077` looked small: tell the user when the server refuses an attachment
or the account is full. Preparing it produced five forks, each of them
complicated. The maintainer's reading was that this is what accidental
complexity looks like from outside: a user story that is simple ("if my
account is full, nothing syncs until I delete something") had turned into
special cases that interact with each other.

The session went looking for the coupling that made it hard, and found
three.

## What made it hard

```text
note waits for its bytes   an outbox hold kept a note from syncing until the
                           server had its attachments. So every attachment
                           problem - offline, too large, a full account -
                           became a note problem needing its own hold rules.
dedupe                     one picture on two notes was one blob. So deleting
                           a picture could not be an act; it had to be
                           inferred later by a sweep over every note.
inferred deletion          the sweep needed five guards against five races.
                           One of them stopped it running while anything
                           waited to be sent - which on a full account is
                           always - so a full account could never get its
                           pictures' space back.
```

Each of these was a reasonable decision on its own, taken days apart. The
problems came from how they combined.

## What was decided, and why

**A note syncs as a note, an attachment as an attachment.** A note is
pushed as soon as it is written. Its attachments move on a loop of their
own, outside the five-second record flush: deletes first, then uploads,
then downloads. A sibling that has the note before the bytes draws the
space the record reserves. A full account or a picture that is too large
is then a fact about the account or the attachment, not about the note.

**An attachment belongs to one note.** Dedupe is gone, and nothing in the
code or the docs should suggest it ever existed. ADR-0014 keeps it as a
rejected alternative with its reasoning: it saves storage in a rare case,
and it makes deleting a question about every other note. A note built from
another note's content (a conflict copy, a version chosen in review, a
restore) seals its pictures again: `attach(open(hash))`. The server copying
the bytes was rejected, because the address is the hash of the bytes and a
copy would need a header the server cannot write.

**Deleting is an act.** Removing a picture asks first, as Keep does
("Delete this image?", no undo), and deletes the blob on the server. A note
leaving a device (delete forever, the trash window, a pulled tombstone)
deletes the blobs it names. The server keeps a marker of no size, so a late
upload of the same bytes is refused and a download says "deleted". The
sweep, its listing endpoint, `:collect`, the grace window and the seq check
are removed. Nothing is inferred, so nothing needs a guard.

The server can see a delete arrive next to a note's purge, just as it can
see an upload arrive next to the push that names it. That timing is
accepted. What the server stores still ties no blob to a note.

**Nobody sees "removed".** A device that has not pulled the edit shows the
picture it holds. A device without the bytes that asks and hears "deleted"
simply does not draw the picture. The sync screen may list local bytes that
no note names, for inspection. Everyday views never do.

**Every device keeps a full copy.** Offline-first should include the
pictures, not only what was scrolled to, and a full copy is what a backup
or a restore starts from. Order of priority:
1. notes
2. recent pulls and pushes
3. attachments, newest notes first
4. history, the least urgent (`F089`)

The web client fetches on demand, because browser storage is bounded and
evictable. That web does not run today was not accepted as a reason to
decide otherwise.

What argued against the full copy, and was accepted:
- a phone holds the whole account
- a first sync downloads everything over any network ("only on Wi-Fi" is
  `F087`)
- a full copy is not a restore on its own: a device must never re-upload
  into an account that came back empty

**A full account pauses what adds and never blocks what frees.** Once
deleting is explicit and never refused, the simple model works: nothing
that adds bytes is sent until there is room, and the client learns there
is room from `GET /account/storage`, which the storage bar on the sync
screen reads anyway. An allowance for small note versions above the limit
was considered, so that text could keep syncing, and dropped: with deletes
freeing space immediately it bought too little to justify a server change.

**Finding big notes and deleting history** is its own task (`F088`). The
server already has per-record figures and `snapshots:purge`. With one note
per attachment, what the notes cost adds up to what the account stores.
Tombstones already count zero bytes.

## The records

This pass rewrote the records instead of appending revisions, at the
maintainer's request and for this pass only. The decisions reverted were a
few days old and not in anyone's hands, so a record describing the design
as it stands, with its reasons, serves the next reader better than a trail
of reversals. The history is in git. `doc/adr/00-RULES.md` is unchanged.

## Outcome

```yaml
decisions:
  - a note is pushed at once; attachments transfer on their own loop,
    outside the record flush (deletes, uploads, downloads)
  - an attachment belongs to one note; dedupe is removed, and a copied note
    seals its pictures again
  - deleting is explicit - removing a picture (confirmed, no undo) or a note
    leaving a device deletes its blobs; the server keeps a zero-byte marker
    that refuses a late upload; the sweep and its endpoints are removed
  - nothing in everyday views says "removed"
  - every non-web device keeps a full copy of the account's attachments,
    behind notes and recent work; web fetches on demand
  - a full account pauses what adds bytes, never what frees them; room is
    read from GET /account/storage
records:
  - ADR-0014 rewritten - one note per attachment, explicit deletion, the
    marker, transfers on their own loop, the full copy; dedupe, inferred
    collection, holding a note and lazy fetching as rejected alternatives
  - ADR-0028 - the attachment hold removed; a full account is a state of the
    account, not a failure classification (§3)
  - ADR-0034 - the sweep and lazy fetching no longer argue for the field
  - ADR-0035 - deleting a blob, not collecting, is what is never refused
tasks:
  - F083  one note per attachment, a copy seals its own        v2
  - F084  delete attachments explicitly, remove the sweep      v2
  - F085  a note syncs at once, attachments on their own loop  v2
  - F086  a full copy of every attachment on the device        v2
  - F077  re-scoped: the full account and too-large, small     v2
  - F087  download attachments only on Wi-Fi                   v4
  - F088  find big notes, delete their history                 v4
  - F089  keep a note's history on the device                  v4
  - U006  web fetches attachments on demand (intention added)
  - T022  deprecated - there is no sweep left to cheapen
still_open:
  - where a conflict copy's byte copy runs relative to fork resolution's
    transaction (F083)
  - the response codes for a deleted address, and where the marker lives
    (F084)
  - what drives the attachment loop and what it reports (F085)
  - how often storage is read while the account is full, and the wording
    (F077)
  - nothing bounds the number of deleted-blob markers beyond the proxy's
    request rate
```
