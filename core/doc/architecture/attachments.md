# A note's pictures

How the core carries an attachment: the framing that seals one, the
three tables that hold it on the device, the pass that moves it, the
order that hands an upload to the shell instead, what the shell
measures before it calls, and what a horizon copy's pictures are.

**The decisions are not here.** What an attachment *is* — a blob at the
hash of its ciphertext, an entry on the note's own record, and an
account that can never say which note holds what — is
[ADR-0014](../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
and
[ADR-0034](../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md),
with the wire in
[`doc/architecture/wire-contract.md`](../../doc/architecture/wire-contract.md)
and the framing specified in
[`doc/encryption.md`](../../doc/encryption.md). This page says how the
core builds it, and nothing that belongs on those.

```text
CD  where each piece lives

 keepclone-crypto   blob_envelope.rs   seal, open, the address
 keepclone-storage  migrations.rs      step 0005: the three tables
 keepclone-sync     blobs.rs           the tables and their rules
                    transfer.rs        the free, uploads, downloads
                    orders.rs          an upload handed to the shell
                    limits.rs          the server's cap on one blob,
                                       read once a session and kept
                    pass.rs            the deletes, first in sync_pass
                    fork.rs            a horizon copy's pictures
 keepclone-core     image.rs           the pixel cap, the envelope's
                                       cost, and the sniff
                    account/           attach, open, remove, the pass
                      attachments.rs
```

No crate of its own was added. The envelope belongs where
`record_envelope` is, because `doc/encryption.md` specifies the two
together; the tables belong in the one migration list that orders every
step; and the transfer needs the engine's `Http`, its clock, its account
state and its transaction, so a crate around it would re-export all
four.

## The framing

```text
0   1    format version (1)
1   4    epoch number, uint32 big-endian
5   24   wrapped-key nonce
29  48   wrapped content key (32 + 16)
77  24   content nonce
101 …    ciphertext + tag

address = sha256(the whole byte string), lowercase hex
```

A fresh content key per blob, wrapped under the keyring's active epoch;
`open_blob` reads the epoch out of the header and asks the keyring for
it. A version byte that is not 1 is refused rather than guessed at.
`OVERHEAD_BYTES` is 117 — the 101-byte header and the tag — and it is
what the plaintext cap is derived from rather than assumed about.

**A blob's length is its picture's length.** The envelope adds 117 bytes
and nothing else: there is no padding field in it, so a record's Padmé
padding ([ADR-0041](../../doc/adr/0041-note-payloads-are-padded.md)) has
no counterpart here, and the account's row size says the file size to the
byte. Padding a picture would cost up to a megabyte per ten on the wire,
in Postgres and on every device that keeps a copy, in both directions,
for a length that is a far weaker signal than a note's — what the account
learns from it is the size of a picture it cannot say is on any note
([`doc/security.md`](../../doc/security.md#what-the-server-knows-anyway)).

`BlobOpenError` splits two failures a caller must tell apart:
`NoKeyForEpoch(n)` becomes readable when that epoch arrives and
`Malformed` never does. The proof is a deterministic vector in the
crate's own tests, at fixed nonces with the address pinned — not a round
trip, which passes for any two functions that agree with each other,
including a pair that agrees on the wrong offsets. There is no file
under `vectors/`: that directory is written by the Dart suite, and the
envelopes have none there
([`crypto.md`](crypto.md#the-vectors-and-where-they-come-from)).

## The bytes live in SQLite, on both targets

Migration steps 0005 and 0010, described column by column in
`keepclone-sync/src/blobs.rs`:

```yaml
blobs:             one row per address this device has sealed or
                   pulled: state (pending | confirmed |
                   deleted_on_account), size_bytes, sealed_at, too_large
blob_contents:     address -> bytes
blob_deletes:      the addresses this device owes the account
blob_delete_waits: (address, waits_on): an address a note deleted here
                   named, and that note; no delete of the address is
                   sent while a wait names it
```

Rows rather than files beside the database: one code path natively and
in the worker, one already-proven way to reach it
(`Storage::transaction`), no fourth port where ADR-0038 names three, and
no filesystem a browser has not got. It costs a database that grows to
hundreds of megabytes and a read that allocates a whole blob — which the
Dart client pays too, both ways — and it buys the property the whole
design rests on: **a row and its bytes are written and removed in one
transaction**, so a pending blob's bytes, the only copy there is, cannot
be orphaned by a process that dies between two writes.

The three states say what the *account* holds, never what this device
holds. `confirmed` means a copy: the free may let it go. `pending` means
these bytes are the only ones anywhere. `deleted_on_account` survives a
restart, so a tile a device removed does not flicker back on every
launch.

What stays in memory, because it must not outlive the process: whether a
pull has reached the end of the log in this session, the addresses a
drawing is waiting on with when to ask again, and the addresses whose
bytes arrived and did not hash.

## The shell measures, and the core decides

A picked picture arrives as plain data: the bytes, and the `width`,
`height` and `mime` the shell's platform decoder read off them. **The
core calls nothing back.**

```rust
attach_picture(note_id, bytes, width, height, mime) -> AttachmentRef
```

Why the numbers come in rather than a port going out: the platform's
decoder knows every format a device produces — HEIC above all — and
applies the camera's orientation tag; a message-shaped command has no
failing-callback-becomes-a-panic path (`U007`); and an attachment that
needs no `await` is an ordinary `Operation` on the same write half as
every other edit, instead of a second asynchronous road. Flutter's
decoder covers Android and iOS and the browser's is about twenty lines,
so the measurement is written twice in total. Cost accepted: the core
trusts its own shell's numbers, and a wrong one distorts the layout of
that person's own note and nothing else. A picture arriving from another
device already carries its dimensions on the note, so one is measured
only where it is attached.

Decoding for display, downscaling and re-encoding are nowhere in the
core: this app re-encodes no picture, and a bounded copy is what a
shell's picker asks the platform for. What stays in Rust is every rule —
the byte cap, the pixel cap, the type sniffed from the leading bytes,
the address — because a rule a shell could get wrong is a rule written
twice.

**The order of the checks is the design**: the size first, so forty
megabytes are refused before anything else is asked; then the type,
sniffed and never believed from a caller, because it travels on the
record and a sibling reads it; then the dimensions the shell handed in,
which ADR-0034 requires of every `image/*` entry; then the pixel count,
which only the dimensions can answer.

**The declared `mime` is not trusted and not written.** The entry
carries the sniffed type; a disagreement is no refusal, because a
shell's cosmetic `image/jpg` must not block a picture every device can
draw. Where the declared value does appear is inside
`PictureUnreadable`'s reason — "the shell called it X; the bytes are not
a picture any shell here draws" — so a bug report says what the shell
believed it was handing over.

### Bytes are not pixels, so there are two caps

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/image.rs
    - core/crates/keepclone-core/src/account/attachments.rs
```

The byte cap is the server's `max_blob_bytes` less the envelope (below)
and `MAX_PIXELS` is `1 << 26`, and dropping the second does not merely
relax a limit — it hands every device a decode it cannot survive. A
two-megabyte PNG may declare twenty thousand by twenty thousand, which
is 1.6 GB of RGBA that no phone holds and that a browser tab dies trying
to allocate rather than refusing. The pixel cap
is one 256 MiB frame at four bytes a pixel: it clears a 5K screenshot and
a 48-megapixel camera file, and refuses that PNG six times over.

Google Keep refuses nothing by pixels, because its server reads the
picture and serves downscaled copies. This one never reads one
(ADR-0001) and re-encodes nothing, so every device decodes the original
and the weakest of them is what the cap is set for. A picture past it is
`PictureTooManyPixels`, not `AttachmentTooLarge`: the second one's
sentence would be a lie about a file that is not too many bytes.

### The byte cap is the server's, and its read is no attempt

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/limits.rs
    - core/crates/keepclone-sync/src/transfer.rs
    - core/crates/keepclone-core/src/account/attachments.rs
```

The server refuses a blob over its own configured maximum with a 413,
and the same bytes are refused on every attempt, so a picture sealed
against a number of the device's own is lost to the first server that
configured a smaller one. The server publishes the number as
`max_blob_bytes` on `GET /server/info` (`doc/architecture/wire-contract.md`),
and `describe_picture` refuses against it less `ENVELOPE_OVERHEAD_BYTES`,
since the server counts the sealed blob and the check counts the
picture. A number below the envelope refuses every picture: the rule is
the server's limit, taken as it comes.

```yaml
when:     the first call of the first transfer pass after an open, and
          of every later pass until one read is answered; never again in
          that session. An operator changes the number by hand, if ever
kept:     the account's `meta` table, so an account opened offline
          refuses against the last number the server said. A move to
          another account drops `meta` with every other table
default:  10 MiB (`wire::DEFAULT_MAX_BLOB_BYTES`) before any read, and
          for a server whose answer names no `max_blob_bytes`
a failure: unreachable, a 5xx, any status but 200, or a 200 whose body
          is not the server's own JSON — one whose `service` is
          `keepclone`, as enrolment asks, so a proxy's or a captive
          portal's answer is never taken for a server naming no
          number: nothing written, the read still owed, and the pass
          goes on to its uploads
pending:  a picture already sealed is not judged again against a lower
          number. The server's own 413, naming `blob_too_large`, stays
          the only thing that marks one; a proxy's 413 marks nothing
          (below, "A 413 marks a picture only when the server says so")
```

**The read goes around the classifier every other call goes through.**
It is sent without the bearer and without the version header, to the
one endpoint exempt from the floor, so a 401 or a 426 on it says nothing
about this session or this build: sent through `blob_answer` or
`record_answer_of`, either would sign the device out or call the app
too old on an answer that means neither. It is also no attempt the
status reads — a transfer whose read failed and moved nothing ends
`Completed`, never offline; the pass's own uploads and downloads are
what say whether the account was reached.

## The facade's surface

```yaml
attach_picture(note_id, bytes, width, height, mime) -> AttachmentRef:
  checks, refuses, seals, stores pending, and adds the entry to the
  open note in one act. A closed note is NoteNotOpen, as every edit's is.
  Synchronous: with no port to await, there is nothing to wait for.
  The attach is no undo step: until uploaded the bytes are the only
  copy, and an undo taking the entry off would owe no delete, so the
  transfer pass would forget them. A wrong picture is taken off with
  remove_attachment, from the viewer
attachment_bytes(address) -> Vec<u8>:
  this device's bytes opened, or one download for what it does not hold.
  Asking also puts the address on what a pass fetches. Its two halves:
  attachment_bytes_asked answers from this device or a stall and marks
  the address wanted, with no request; attachment_bytes_start, at the
  ask's turn, reads the device again and makes the download, its
  sent_at the clock then. Through the application at most two drawings'
  downloads are out at once, the last asked first
  (below, "A drawing's downloads go two at a time")
remove_attachment(note_id, address) -> Edit:
  takes the entry off and queues the blob's delete in the same
  transaction, unless a note still names the address by then. The
  removal is no undo step (ADR-0014 §5, as Keep): the bytes go with
  it, so no undo or redo puts the entry back. An upload of that
  picture already out is dropped: the application cancels the transfer
  pass (below, "A removal stops its picture's upload")
uploading_a_removed_picture() -> bool:
  whether the transfer's call out is an upload of an address this
  device now owes a delete of; false without a read while no upload is
  out. What the application cancels the pass on
transfer_pass() -> TransferOutcome:
  the pass beside sync_pass. It names the addresses it uploaded, the
  ones the server's 413 refused, the ones rejected with a status no
  blob answer reads (a proxy's 413 among them), the ones it downloaded
  and the ones the account answered deleted, and marks every open note
  naming an uploaded, refused or deleted address as changed — on either
  answer: a pass that ends in an error has committed what it moved
  before it, and those notes are marked all the same. A rejected
  address marks no note, since its delivery did not move; it fails the
  attempt the status reads (application-api.md, "The status")
last_transfer_moved() -> TransferMoved:
  what the transfer pass that ran last moved, by address, on either
  answer; the engine writes each entry as its row commits and clears
  the record as a pass starts
attachments_not_on_device() -> usize:
  what a sync screen says; a count, because an entry carries no size.
  It counts the pictures that can still arrive: an address the account
  answered deleted with no bytes here is left out, as the card leaves
  it out (below), and so is one whose bytes did not hash. The open note
  is read from the engine's kept copy, every other note from the note
  index (application-api.md, "The count of pictures not on this device
  reads the open note from the kept copy")
missing_attachments() -> AttachmentsNotOnDevice:
  the same pictures by address, the notes naming them, the ones whose
  last download stalled and when the latest did, and the ones the
  account answered "not stored" with the notes naming them: the
  count's one read and the engine's memory, what four of the status's
  fields beside the count are filled from (application-api.md, "The
  status")
trashed_among(note_ids) -> Vec<String>:
  those of the notes in the trash, each read by its key from its index
  entry, the open one from its session: the status's fifth field, asked
  only for the notes whose picture was not stored
end_picture_wait(address):
  one picture's waits ended, a 404's and a stall's, keeping their
  length: a person's tap on its tile (TryPictureAgain); every other
  picture waits as it did. A string that is not an address is refused
undelivered_attachments() -> UndeliveredAttachments:
  the addresses this device still owes the account, and those the
  account refused as too large: one read of the pending rows
attachment_standing() -> AttachmentStanding:
  what a card and the editor answer every picture against: the above,
  and the addresses the account deleted that this device holds no
  bytes for, which neither draws (below)
notes_with_refused_attachments() -> Vec<RefusedPictures>:
  the live notes naming a refused picture, each with how many of its
  pictures that is; a trashed note is left out. No note is decoded
  unless a refused row exists, and the listing that is decoded carries
  both the entries and the trash stamp, so neither costs a second read
notes_with_owed_attachments() -> Vec<String>:
  the notes naming a picture still owed, trashed ones included, by id
  and with no count; no note is decoded unless an owed row exists
  (application-api.md, "The status")
```

**Where the `too_large` mark surfaces.** `blobs::pending()` filters it
out, because that is the upload queue; a separate read of every
pending row, refused ones included, answers each picture's `delivery`
on a card and in a note
(`Owed` or `TooLarge`, and `Delivered` for any address with no pending
row), and the status's `notes_with_pictures_too_large` names each live
note holding one, with how many — a trashed note is left out, because
the trash is read-only and a restore brings it back into the list.
An owed picture surfaces the same way, as `Owed` on the picture and
its note's id in `notes_with_pictures_owed`, trashed notes included.
None of it touches health: the note synced, so ADR-0032
has the picture, its viewer and the sync screen say it
(`application-api.md`, "The card" and "The status"). An upload the
account answers deleted (410) moves the picture from `Owed` to
`Delivered`, its card with it, and marks the open note naming it.

Every refusal is a variant carrying its numbers, so a binding turns it
into a kind and a sentence: `AttachmentTooLarge`, `PictureTooManyPixels`,
`PictureUnreadable`, `BlobNotYetStored`, `BlobDeleted`,
`BlobAddressMismatch`, `AccountFull`.

**`NoteOperation` gains no attachment variant.** An operation a shell
could run with an arbitrary string would put an address on a note with no
bytes behind it, which is the one thing content addressing cannot recover
from. The application API's `Operation::AttachPicture` and
`RemoveAttachment` route to these two methods rather than through
`edit_note` (`application-api.md`), which is what keeps that property
while still making an attachment an edit of the note.

## A picture the account deleted is drawn nowhere

ADR-0014's table ("What a device draws") says a picture the account
answered deleted draws no tile. **The core leaves it out**:
`attachments_of` (`application/cards.rs`), the one function the card
and the editor's note are both answered through, drops every address
that is `deleted_on_account` and has no bytes on this device, so a
shell packs its collage from the shorter list and predicts the card's
height from it, with no glyph and no "removed" mark. A device that
holds the bytes — the one that attached the picture, or one that
downloaded it — keeps drawing it until the edit that removed it
arrives, as the table's first row says.

**The status's count follows the same rule.** `attachments_not_on_device`
answers "can I go offline now", and a picture that can never arrive
would keep that answer "no". So `blobs::not_on_device` takes the same
set, `deleted_not_held`, out of what it counts, and the picture gets no
sentence of its own: nothing a person does brings it, and ADR-0032
(r2026-10-06) leaves a picture that can never arrive to its tile, which
ADR-0014 does not draw. A picture the account has not answered deleted
stays counted, one whose download answered "not stored yet" included:
this device cannot tell that from a picture on its way
([below](#a-picture-never-stored-keeps-synced-off-for-good)).

**A picture whose bytes did not hash is left out the same way**, for
the rest of the process: the engine refuses the address
(`refused_blobs`), no pass and no *Sync now* asks for it again, and its
tile draws the broken glyph. Counting it would hold the sync screen's
headline off "synced" over a picture whose tile already says it cannot
be displayed. It is taken out in the engine
(`SyncEngine::blobs_not_on_device`), after the query, since the refusal
is memory and not a row. The status's notes, stalled pictures and
count all come from that one answer, so a note naming only such
pictures is listed nowhere.

The state is the persisted row, so a restarted device leaves the
picture out from its first answer and asks the account nothing. It is
learnt three ways, and each moves what draws it in the answer that
learnt it: a transfer pass's download or an upload answered 410 (the
step's `deleted`, which marks the open notes naming it; the views are
rebuilt because what they answer against moved), and a drawing's
`AttachmentBytes` answered deleted, which rebuilds the views and
reports the open note naming it from the call's arrival. Each restates
the status in the same answer: a transfer step always does, and a
drawing's download does for every answer, since bytes it stored take a
picture out of the count as well. A shell could
not do this itself: on a phone the full copy downloads every picture,
so a deletion is learnt by a pass nothing on screen asked, and a tile
that failed once never asks again.

### A picture never stored keeps "synced" off for good

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/blobs.rs
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-sync/src/transfer.rs
    - core/crates/keepclone-core/src/application/status.rs
```

A 404 on a download is "not yet, never gone" (ADR-0014 §6), so a
device cannot tell a picture still on another device's uplink from one
that will never come. Both stay counted, their notes listed on the sync
screen, and the screen's headline stays off "Everything is synced"
(ADR-0032's 2026-10-06 revision) — for good, for the second kind. Two
cases are that kind:

```yaml
lost:      phone A attaches a photo and is lost or wiped before the
           photo went up. The note reached the account; the photo never
           will. The ordinary case
too_large: phone A's photo is refused as too large (the server's 413).
           A says "Too large for this server" on its tile and holds
           nothing off itself. Rare: A refuses an oversized photo before
           it is written into the note, so the server's 413 needs its
           limit lowered below what A last read. A proxy in front whose
           body limit is below it is not this case: A keeps the photo
           owed and sends it again on every pass
on_B:      phone B pulls the note, is answered 404 for the photo for
           ever, and reads "Your changes are on the server. Some
           pictures are not on this device yet." with the note listed,
           never "Everything is synced"; its tile is a plain grey box
```

This is RFC008's answer: option a, true as far as the device knows,
and **the person is told it and given the way out**. The engine keeps
which pictures the account answered "not stored" the last time they
were asked for — a wait that has grown, which only that answer writes
(`wait_longer`) — and the status names their notes
(`notes_with_pictures_not_stored`). The sync screen's card for such a
note says the picture was not on the server when this device last
asked, and that if the device that added it is gone, deleting the
picture in the note is the way out; the note's grey tile opens the
viewer, whose Delete does it ([below](#the-not-stored-list-is-the-last-answer-not-what-the-account-holds-now)).
A lost device has no other answer: the server cannot know which
pictures a note names, so only a person can say the picture is not
coming. A note naming a stalled picture is left out of that list, since
a stall shows the account holds the picture and the stall's line is
what the screen says. The list is memory, as the waits are: a restarted
device names no note until the account answers again.

**Not a defect to fix here by a count of waits**: a 404 that has
reached its longest wait some number of times is still "not yet" to
every rule above, and stopping the count there would drop a slow
uploader behind it from the headline too early.
`application_transfer.rs`'s
`a_picture_never_stored_stays_counted_after_the_longest_waits` keeps a
picture answered 404 through ten longest waits counted and its note
listed as not stored, so a change that drops it turns that test red
rather than landing silently.

### The not-stored list is the last answer, not what the account holds now

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/engine.rs
    - mobile/lib/sync/sync_words.dart
```

`notes_with_pictures_not_stored` names a note from the account's
answer the last time this device asked for its picture, and nothing
moves it until the next ask: the 404's wait, up to four minutes; a
transfer pass, whose downloads take turns with this device's own
uploads, so each pass asks after at most one upload (ADR-0014 §8); no
pass at all offline or in the background. The other device's upload can
land a minute after the answer, and the list still names the note.

So **the words say what this device was told, never what the other
device did**: "Not on the server when this device last asked." A sentence
stating that the device that added the picture has not uploaded it is
false for as long as the list lags, and a person who believes it
deletes a picture that is safe on the server.

**The way out asks again first.** It is "Open note", then the grey
tile, then the viewer's Delete, and the tile's drawing asks the account
on its own call, beside the transfer: a 404's wait does not hold a
drawing back, only a stall does (`transfer.rs`, `want_download`), and a
tile whose load failed is evicted from the image cache, so the tile
drawn anew asks again (`mobile/doc/architecture/pictures.md`, "A failed
image load stays in the cache"). Bytes stored since land, the drawing's
answer restates the status without the note, and the tile draws the
picture instead of a box to delete.
`application_transfer.rs`'s
`a_drawing_asks_again_for_a_picture_told_not_stored_and_lands_it` and
the shell's `note_pictures_test.dart` ("opening a note listed as not
stored asks for its picture again") pin the two halves.

### The list a card draws is not the note's list

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/cards.rs
    - core/crates/keepclone-core/src/application/editor.rs
    - mobile/lib/notes/editor/open_note_editor.dart
```

`Card.attachments` and the editor's `Note.attachments` are what is
drawn, and on a device that learnt a deletion they are shorter than the
note's own entries. **Nothing may build a write, a copy, a free or an
upload from them**: a list read back from what the editor drew and
written to the note would take the deleted entry off — a removal this
device never made, a delete queued for an address the account has
already let go, and a version pushed to every other device saying the
person removed the picture here. Every write reads the document's own
`attachments`, which keeps the entry until the edit that removed it
arrives from the device that did. The shell's own commands name a
picture by its hash (`RemoveAttachment`), never by a list, and
`an_edit_after_a_picture_deleted_on_the_account_keeps_its_entry`
(`tests/application_sync.rs`) pins that a write after the deletion was
learnt still names every entry the record named, and
`a_picture_deleted_on_the_account_leaves_the_card_and_the_note` that
learning it writes nothing: the other device still reads every entry
after this one's next pass.

**One shell reader decides a write from the drawn list.**
`OpenNoteEditor._readHoldsNothing`, in the editor slice's
`open_note_editor.dart`, reads the note on leaving a note just created
here, and trashes it when `Note.attachments` is empty and the title and
body are blank. A picture left out makes that list empty for a note
whose record still names it. It was weighed and is benign today: the
check runs only for a note this device created in this editor session,
so the only way to reach it is another device adding a picture to that
new note and then removing it — and the edit that removed it empties
the note's record anyway, so the trash is what the note would come to
once the edit arrives. A shell never sees the note's own entries, so a
reader that widens that check to notes it did not just create, or that
decides anything else from the drawn list, needs the core to answer
the question from the record instead.

## The transfer runs beside the flush, and the deletes do not

```text
SD  transfer_pass

 free      every row no note names any more, and the account is owed no
           delete of — an address a wait names counts as owed —
           loses its row and its bytes
 upload    what a note names and the account has not stored, oldest
           first; nothing at all while the account is full
 download  what the notes name and this device holds no bytes for, once
           this session's pull has reached the end of the log: what a
           drawing is waiting on first, the most recently updated note's
           next; nothing while a drawing's own download waits its turn
           or is out
```

The deletes are not in it. They are an act (ADR-0014 §5) and they go out
in `sync_pass`, before the record deletes, the pull and the push: on a
full account the room a delete frees has to be free before the edit's
version asks for it. Two acts delete — a local write that drops an entry,
and a note leaving the device — and applying a version from the account
deletes nothing.

**A note deleted here owes its pictures' deletes once the server takes
the note's own**, not when it leaves the device: the server refuses that
delete over a restore this device never saw, and the note then comes back
naming the same pictures. Until then the note waits on every address it
named, and no delete of a waited address is sent, whichever act owed it;
taken, the owed ones go in the same pass, after the record deletes and
still before the pull and the push; a row of the note that applies again
drops the deletes of the addresses it waited on. The wait is written
also for an address another note still names: on a device holding both
halves of another device's keep-the-copy, two notes name one address for
a while (ADR-0014 §4), and the one deleted first names nothing once
deleted, so the other's taken delete must not remove the picture it may
come back showing. A pending picture keeps its only copy all the while,
because the free counts a waited address as owed. A note whose tombstone
is pulled owes them at once, unless a wait holds them
([`sync.md`](sync.md#a-notes-delete-is-stored-state-not-a-step-of-the-pass),
ADR-0014's revisions).

What each answer to an upload does:

```yaml
200 / 201:        confirmed; the row leaves the pending set
507 account_full: the row stays pending, the account becomes full, and
                  no further blob is sent until a storage read shows room.
                  A read that answers no figure changes nothing, and the
                  pass goes on to its downloads
413 blob_too_large: the server's own 413, its body naming the code. The
                  row stays pending and is marked, for good. No pass
                  sends it again and nothing clears the mark: the person
                  removes or replaces the picture. With the cap read
                  before the seal, it means the server lowered its number
                  after the picture was sealed
413, any other body: a reverse proxy in front, whose body limit is below
                  the server's number, refused the bytes the server never
                  saw. Read as the 400 below: owed, unmarked, `rejected`,
                  sent again on every pass, and stored on the first pass
                  after the proxy lets it through (backend/README.md,
                  "Bounding one blob"; below, "A 413 marks a picture only
                  when the server says so")
410 blob_deleted: the debt goes and the address is remembered deleted.
                  The bytes stay until the edit that removed the picture
                  arrives, and the free takes them (§6)
400 hash_mismatch: this build sealed or hashed wrongly. The row stays
                  pending — dropping it would lose the only copy there is
                  — and the address is named `rejected`, as is any other
                  status no blob answer reads (a proxy's 403 or 413):
                  refused again on every pass, so the transfer is a failed
                  attempt (ADR-0032, 2026-09-24). The pass goes on to the
                  next upload
unreachable / 5xx / 429: the row stays pending and the pass sends no
                  other upload; its downloads go on, and it ends with this
                  failure unless a later call ends it with its own
                  ([below](#a-failed-upload-ends-the-uploads-not-the-pass-and-the-pass-keeps-its-failure)).
                  A bound that expired is unreachable, and so is a status
                  whose body never came: whether the account took the
                  bytes is unknown, so the whole picture goes again,
                  answered 200 if it had
401 / 426:        the account's state, recorded as for any call; the pass
                  ends at once
```

And to a download: bytes that hash are kept, **whether or not a key here
opens them** — an epoch this device has not been given yet arrives later,
and the picture is then drawn without a second download. Bytes that do
not hash are kept nowhere and the address is refused for the rest of the
process. A 404 is "not yet" and starts a wait that doubles from two
seconds to four minutes; a 410 is remembered as deleted. A body is
waited for as long as it keeps arriving, at any size, and stalls once
no byte has come for 30 s
([`sync.md`](sync.md#every-request-is-bounded-by-phase-or-a-silent-server-holds-its-pass)).
**A body that stalled after its headers** (`Unreachable::AfterHeaders`)
puts that address off for a wait of its own, four minutes doubling to
an hour and never less than twice what the stall cost, in which
neither a pass nor a drawing asks for it
([below](#a-stalled-downloads-put-off-has-to-outlast-the-stall)). The
server answered, so the stall is the picture's and not the device's
(ADR-0032, 2026-10-06): the pass goes on to its next download and ends
`Completed`, which the status reads as neither offline nor failed. A
drawing's own download of it is still refused as unreachable. No
headers at all is about the route: it ends the pass unreachable and
puts nothing off. A person's *Sync now* ends both waits and keeps their
length; a refused address is no wait, and stays refused. **While a
drawing's own download waits its turn or is out, a pass starts no
download**: its uploads go on, and it then ends as a pass owing no
download does, with the downloads left to a later pass
([below](#a-drawings-downloads-go-two-at-a-time-the-last-asked-first)).

**The pass is steps, with the network between them.** Its first step
is the free and its walk, one transaction, and the first request; each
later step takes one call's answer, writes what it means in a
transaction of its own and hands back the next request or the end
(`SyncEngine::transfer_start`, `transfer_answer`). The request borrows
nothing of the engine, so the application parks the pass on it and
serves commands until the answer comes back
([`application-api.md`](application-api.md#what-this-module-does-not-own));
`transfer_pass` drives the same steps in one call, which is what the
engine's own tests and `Account::transfer_pass` run. Every write after
a call re-reads what it changes inside its own transaction — a
confirm, a 413's mark, a 410, a download's bytes, a 507's cursor and
the storage read after it — so none stands on a read made before the
wait.

**Uploads and downloads take turns while both are owed**, an upload
first (ADR-0014 §8, 2026-10-10). Every pass starts with the oldest owed
upload, since it is the only copy, and then alternates: an upload, a
download, an upload. Either alone runs on until it is done or the
budget ends the pass. So a backlog of this device's own photos holds a
picture another device stored back by one upload per pass, not until
the last photo is up — twenty 1 MiB photos on a 100 kbit/s uplink take
about 28 minutes to go up (arithmetic, not measured). The cost is on
the other side: while downloads are owed, each upload waits up to one
download more, and with a download bounded only by its no-progress
window that one download can last minutes on a slow downlink. No turn
carries into the next pass, so each pass, and each return to the app,
starts with an upload.

**A pass ends at its budget.** It checks the time on the engine's clock
since it started after each download, and after an upload only when no
download is owed; once `TRANSFER_BUDGET_MILLIS` (30 s) is spent it ends
`Completed`, or with its failed upload's outcome, and leaves the rest to
the next pass, in the same order. The check comes after the call, so
every pass makes at least one whatever it costs, and one of each while
both are owed: a pass may run one upload and one download past its
budget. "A download is owed" there asks what the next download would
ask, a drawing waiting beside the step included: while one waits, the
pass may send no download, so the budget ends it after an upload as
though none were owed. A parked pass keeps no command waiting
with its length; what it does hold is the one transfer in flight, so a
picture attached while a long run of downloads is under way — a first
sync — waits for the next pass to go up. The budget bounds that wait
and how stale the pass's plan grows, and keeps the free's walk of every
closed note to one per 30 s rather than one per picture. Time rather
than a count, because one picture per pass starves everything behind an
upload the account refuses on every pass, and rather than bytes, which
miss the link's speed. The next pass is due 5 s after this one started.

### A failed upload ends the uploads, not the pass, and the pass keeps its failure

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/transfer.rs
    - core/crates/keepclone-core/src/application/sync.rs
```

An upload that ends unreachable, in a 5xx or a 429, or with its body
lost after the headers ends that pass's uploads and not the pass. A
`GET` can work where a `PUT` does not: an uplink too slow for the
upload's bound, a proxy or a heap that fails a large body and serves a
download. Ending the pass there would leave every picture another
device stored undownloaded for as long as one upload kept failing — for
good, on such a link. On a route that is really gone the download after
it fails too, at the cost of one more failed call per pass, and ends
the pass with its own outcome.

The pass sends no other upload after the failure: on a link or a server
that fails uploads, each later picture would spend its own bound the
same way. The row stays pending and is the oldest owed in the next
pass, which starts with it.

**The pass ends with the upload's failure**, unless a later call ends
it with its own, though downloads landed in it. Only a transfer that
completes clears a transfer's failure (ADR-0032, 2026-09-14), and the
application reads the outcome (`record_transfer` in
`application/sync.rs`): a pass that ended `Completed` once a download
landed would read a photo that never goes up as synced. The downloads
are not lost to it: each step's landed pictures raise
`AttachmentsArrived` as they land, whatever the end. A 401 or a 426 is
the account's state, which every later call meets the same way, so it
still ends the pass at once.

### One transfer pass is in flight, and a cancelled one's answer is dropped by ticket

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/transfer.rs
    - core/crates/keepclone-core/src/application/session.rs
    - core/bindings/flutter/src/actor.rs
```

The engine keeps one plan, and `transfer_start` forgets whatever pass
was in flight: a second pass started beside a parked one would orphan
the first's call and answer it into the second's plan. So the
application starts none while one is parked — a `TransferPass` sent
meanwhile answers `Accepted`, stamps nothing, sends nothing and raises
no `PassFinished` — and the schedule names no transfer until the
running one ends, so a shell that follows it never asks.

A cancel — a sign-out, the server's drop, a removal of the picture
going up ([below](#a-removal-stops-its-pictures-upload)), or
`Background` and `GoingAway` unless the call out is an upload already
sent
([below](#leaving-the-app-lets-an-upload-already-out-run-on-and-starts-nothing-after-it))
— forgets the plan and raises `PassFinished { Cancelled }`. What the
earlier steps committed stays and the rest is still owed; how the last
transfer ended is left as it was. **The call is not the pass's to take
back**: it is out at the network, and its answer may still arrive. Each
call carries a ticket, unique in the process, and an answer whose
ticket is not the call the pass waits on is ignored — writes nothing,
raises nothing — even after a sign-out and another account opened in
the same process. The phone's loop drops the cancelled call as well, so
an upload cut off that way goes whole on a later pass.

`keeps_every_attachment` is the one switch: true where storage is the
disk's, false in a browser, which downloads only what something asked to
draw (ADR-0014 r13). It is a property of the target rather than of the
account, so nothing on the wire carries it and the facade derives it from
the build rather than taking it from a shell.

### Leaving the app lets an upload already out run on, and starts nothing after it

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/transfer.rs
    - core/crates/keepclone-core/src/application/sync.rs
```

A `Background` or `GoingAway` whose transfer pass has an upload on the
wire does not cancel that pass. The upload is the only copy of the
picture, and an upload sends it whole: on a slow link a large picture
that every departure cut off would never go up for a person who leaves
the app more often than it takes. So `leave_transfer` marks the pass
and raises nothing; the ticket stays the one the pass waits on, so the
phone's loop keeps the call, and the lifecycle command still waits only
for the flush.

```text
SC  the transfer pass in flight, at a departure

  upload sent ──Background / GoingAway──▶ kept (raises nothing)
  download, or a request not yet taken ──▶ cancelled
  kept ──answer, app still away──▶ the step is written and raised;
                                   no next call; PassFinished { Cancelled }
  kept ──Foreground, then the answer──▶ the pass goes on as before
  kept ──sign-out / the server's drop / its picture removed──▶ cancelled
```

**Nothing new starts while the app is away** (ADR-0014 §7). The kept
upload's answer is stepped as any answer is, and the picture is stored;
if the step asks for another call, the call is dropped and the pass
ends cancelled, so the next owed picture waits for the return. A
download out is let go, since inbound freshness is no reason to work in
the background (ADR-0021), and so is a request the shell has not taken
yet, since sending it would be an upload started while away. A kept
pass's `PassFinished` comes with its answer, not with the lifecycle
command, so a shell must not wait for one at a departure.

**The app lets the call run; the phone may not.** Android may cut a
left app's network, freeze its process or end it. A frozen process
sends nothing more, and the call's time bound counts the frozen time,
so at the thaw it may end unreachable at once; an ended process takes
the call with it. Either way the picture goes whole on a later pass,
the pass starts with an upload, and each return to the app tries again
first.

**On Android 16 the network goes first, about ten seconds after the
app leaves.** Measured on the emulator image `sdk_gphone16k_x86_64`
(`BE2A.250530.026.F3`), with the uplink held to 320 kbit/s: a 4.4 MB
upload went on for 5 to 10 seconds after the app left the front, then
stopped. The system had blocked the app's network (`dumpsys netpolicy`:
`blocked=APP_BACKGROUND`) while the process still ran, and froze the
process about 70 seconds after it left, with the launcher or Settings
in front alike. At the return the stalled call did not resume, and the
upload went again whole. On such a phone the kept call gains those few
seconds and no more.

### A 507 is not a 5xx

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/http.rs
    - core/crates/keepclone-sync/src/transfer.rs
```

`SyncEngine::stop_or_response` (`http.rs`) deliberately classifies
only two statuses — 426 and 401, the two that are the account's own
state and have to be recorded the same way for every caller — and
hands everything else to the classifier for the endpoint. It would read
better with the 429-and-5xx sweep in the shared half, and that is exactly
the bug: **507 sits inside
`500..=599`**, so a full account comes back as "the server is not
answering right now", the row is not marked, and the storage baseline
that ends the full state is never read. Each classifier reads 507 before
it reaches the range.

The two classifiers exist for the same reason. For a record, a 404 or a
410 is a server nothing here recognises. For a blob they are opposite
instructions to a device: an address never stored may still receive its
bytes, and a deleted one never will.

### A 413 marks a picture only when the server says so

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/http.rs
    - core/crates/keepclone-sync/src/transfer.rs
```

`blob_answer` (`http.rs`) reads a 413's body, the only refusal whose
body a blob call reads, and takes it as `TooLarge` only when it names
`blob_too_large` (`wire::BLOB_TOO_LARGE`). Every 413 the server sends
names it. A reverse proxy in front of the server answers 413 with a
page of its own when its body limit is below the server's cap, and the
server never saw those bytes. **Read as `413 => TooLarge`, the proxy's
answer marks the picture for good**: `blobs::pending` leaves it out,
only a confirm clears the mark, and nothing will send the bytes that
would confirm it. A photo taken with the app's camera has no copy
outside the app, so it never leaves the phone, even after the operator
raises the proxy's limit.

So a 413 without the code falls to `Refused`, as a proxy's 403 does:
the picture stays owed, is named `rejected`, the transfer is a failed
attempt, and the pass goes on to its next upload. Every pass sends it
again, the whole picture each time, until the proxy lets it through.
A proxy that rewrites the server's own error pages (nginx's
`proxy_intercept_errors`) turns the server's 413 into this case too:
the picture is then sent again for good instead of marked
(`backend/README.md`, "Bounding one blob").

### A removal stops its picture's upload

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/transfer.rs
    - core/crates/keepclone-sync/src/transfer.rs
```

A picture taken off its note, its note deleted forever here, or its
note's delete pulled while its upload is out would otherwise go up
whole and then be deleted: on a slow link minutes of `Uploading`, a
sync screen saying changes have not reached the server with no picture
listed, and every other picture waiting behind it. So after every
writing command and every record step the application asks whether the
transfer's call out is an upload of an address this device now owes a
delete of (`Account::uploading_a_removed_picture`), and if so cancels
the pass as a sign-out does: the ticket changes, the phone's loop
drops the call, and `PassFinished { Cancelled }` is the command's last
event, after its status, so the status it restates no longer reads
`Uploading`. An upload not sent yet is skipped the same way, in the
step that would send it (`next_upload`). The next transfer is due at
once when the cancelled one started 5 s or more before, and its free
lets the removed row go once the record pass has sent its delete.

**The cancel frees the app, not the link.** Dropping the call closes
its connection, and whatever of the body the phone has already copied
into that connection's send buffer a closed connection still sends: on
an emulator shaped to 16 kbit/s the rest of a 150 KB picture's body
went out after the delete (B179's device check; one run, one size, so
how much a buffer holds is not known). The status, the schedule and
the next transfer no longer wait on it; the data and the link time
are still spent.

```text
SC  the transfer's upload out, against a removal

  upload of A out ──a command or record step queues A's delete──▶
      cancelled; the call dropped; the rest owed to the next pass
  upload of A out ──a keystroke, another picture removed──▶ unchanged
  A queued, not sent ──A's delete queued──▶ skipped; the pass goes on
  download out ──anything──▶ unchanged
```

**"Removed" is "this device owes a delete of the address"**: one read
of `blob_deletes` by key, whether or not a wait holds the delete back.
Every act that queues a delete has just found no note naming the
address, so no walk of the notes runs per command; the read runs only
while an upload is out. A stop the read gets wrong costs one upload
sent again whole and never a picture: the row stays pending with its
bytes. That is the case of a note deleted here whose delete the server
refuses — the note comes back naming the picture, and it goes up on a
pass after the return. A removal another device made arrives as an
edit, which owes no delete (ADR-0014 §5), so that upload runs on and
is answered 410 or stored and freed; it needs another device to remove
a picture this one has not finished sending. **Every removal still
sends its `DELETE`**, also for a picture whose upload was stopped: the
dropped body may have been stored all the same, and the marker counts
no bytes.

### A transfer that ends `Completed` may leave pictures owed

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/transfer.rs
```

`Completed` says nothing failed, not that nothing is left: a pass that
spent its budget ends `Completed` with uploads still pending and
downloads not made. What is still owed is read from the rows, never
from the outcome — `notes_with_pictures_owed`, `has_undelivered_work`
and `attachments_not_on_device` in the status, `owes_uploads` and
`undelivered_blobs` on the engine. A caller that took a `Completed`
transfer as "the pictures are through" would draw pictures as
delivered that are still on this device only.

The budget is on the engine's `Clock`, so a test whose fake advances
the clock inside a pass (`FakeServer::on_each_blob_call`) ends a
transfer early; the engine's other tests advance it only between
passes and move nothing. 30 s is chosen, not measured: the pass waits
at the network without holding the core, so its length costs no
command, and what the figure bounds is how long a picture attached
mid-pass waits for the next one.

### A stalled download's put-off has to outlast the stall

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/transfer.rs
```

A download whose body stalls costs the pass everything from sending the
call to giving up: next to nothing when the server cuts the body off,
the 30 s window when the body goes silent, and on top of either as
long as the picture came before — for a large picture on a slow link,
many minutes. That spends the pass's budget, so the pass
ends after it, and the next transfer is due 5 s after the
last one *started*: it is due the moment the stalled pass ends. A
put-off shorter than the stall is over before the next pass, and the
picture holds the one transfer most of the time. So a stall has its
own wait, apart from a 404's, and it is never less than twice what the
stall cost, on the engine's clock: the picture takes at most a third
of the time on any repeat, however long its stalls run. A stall that
cost little waits `FIRST_STALL_WAIT_MILLIS`, four minutes; each further
stall doubles the wait, up to an hour (`LONGEST_STALL_WAIT_MILLIS`),
about 3% of the time for a stall that cost two minutes. The hour caps
the doubling, not the floor: a stall that cost 40 minutes waits 80.
`put_off_stalled` takes the call's `sent_at` for it.

**What the wait protects is the link, not the core.** A transfer pass
waits at the network without holding the core, and a drawing's
`AttachmentBytes` is parked on its call (`application-api.md`, "What
this module does not own"), so a stall holds no command. It holds the
one transfer in flight, every picture queued behind it, and the link:
a drawing asks each time it is drawn, so without the wait every draw
of a stalling picture would spend the link a stall on it again.

Three things keep it honest, each with a test in `tests/attachments.rs`:

```yaml
counted_after_the_call: the wait runs from the clock read once the call
                        gave up, never the one read before it was sent;
                        a stall has spent its cost by then, and a long
                        one waits twice that cost after it
not_wanted:             the address is kept in `stalled_blobs`, not in
                        `wanted_blobs`, so a stall never moves it to the
                        head of the download queue
drawings_too:           `download_blob` inside the wait answers the
                        stall's unreachable without a request; a drawing
                        asks each time it is drawn
```

The clock and a person's *Sync now* end the wait; no pass the schedule
sends does. It lives in memory on the engine, as a 404's does: a
restarted app asks for the picture again at once, one fresh attempt,
and a stall then starts the four minutes over.

**The wait is the schedule's, not the person's.** ADR-0032's 2026-10-06
revision has *Sync now* end the wait and try at once, keeping its
length, so a picture that stalls again waits the longer of twice what
that stall cost and twice its last wait, the doubling capped at the
hour: after an 80-minute wait, a stall that cost little waits 60.
`SyncEngine::end_picture_waits` does that for a stall's wait and a
404's alike, and `SyncNow` calls it and makes a
transfer due (`application-api.md`). The return to the front and a
scheduled transfer end no wait: they are not a person asking. The same
revision's retry on the picture's tile is a person asking too, for one
picture: `SyncEngine::end_picture_wait` ends that address's waits,
keeping their length, and the tile's next drawing asks without waiting
out the stall, ahead of every drawing asked before it; every other
picture's wait stands, so the link stays protected from the pictures
nobody tapped.

**The stall's instant is kept beside its wait** (`Stall::stalled_at`),
written by `put_off_stalled` and moved by nothing else, so the sync
screen's "tried N minutes ago" names the last try that failed: *Sync
now* and a tile's retry move the wait and leave the instant, and the
next stall moves both. The status reads the addresses still missing
that have an entry here (`stalled_pictures`) and the latest instant
among them (`last_stall_at`); the entry goes when the bytes land or the
account answers deleted.

### A drawing's downloads go two at a time, the last asked first

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/calls.rs
    - core/crates/keepclone-sync/src/transfer.rs
```

Downloads that share a link each get a share of it, so twenty pictures
asked for at once all finish near the end, at about twenty times one
picture's time: a screen of tiles stays grey for minutes on a slow
link, then fills at once. Keep does not show this, because its server
reads each picture and serves a small copy for a tile, a few kilobytes.
Here the server reads nothing (ADR-0001), so every tile costs the
whole picture, up to 2560 pixels across, and the order the downloads
go in decides when the first tile fills.

So the application holds a drawing's `AttachmentBytes` in its parked
commands with no request, and `take_call` hands out a drawing's
download only while fewer than `DRAWINGS_OUT_AT_ONCE` (2) are out:
the first picture arrives in about two pictures' time. Two rather
than one, so a fast link has the next request out while the last
body comes, and one stalling picture holds half the downloads rather
than all of them; chosen, not measured. The passes' calls and the
other parked commands — the device list, a revocation, the passphrase
and API key commands — are not counted and go at once.

```yaml
the order:     the ask made last goes next. No ask is withdrawn — a
               tile that left the screen cannot say so — so the screen
               the person is on is the one that asked last: opening a
               note, or a tap to try a picture again, goes before the
               list behind it. A screen's own tiles fill from the last
               one built
its turn:      the device is read again first. Bytes another download
               landed, a deletion learnt, a stall's put-off answer the
               ask with no request; otherwise the download is made then,
               and its sent_at is the clock then, so a stall's put-off
               counts from when it went out, never the time it queued
one per picture: an ask whose picture already has a drawing's download
               out waits behind it, and at its turn is answered from
               what that one left. A card tile and the editor ask for
               one picture under two keys; a second download of a
               picture half down costs the whole picture again
the transfer:  while any drawing's ask waits or is out, a transfer step
               starts no download (`Drawings`, read from the parked
               commands as each step starts and stored nowhere). ADR-0014
               §8 puts the transfer's downloads behind what a drawing
               waits on; this keeps them behind it on the link as well.
               Its uploads, the free and the limits read go on
dispatch:      `Application::dispatch` and `Session::dispatch` drive one
               command's call in place and are not counted: a caller
               with nothing else to serve has nothing else out
```

**An ask that left the screen still downloads in its turn.** On a phone
the full copy downloads every picture anyway (ADR-0014 §8), so it costs
no extra bytes, only its place in the order. A screen that keeps asking
— a person scrolling a long list for minutes — holds the transfer's
downloads all the while; every ask is a picture the full copy wants
too. A transfer's download already out when a drawing asks for the same
picture is not stopped, so that picture can be fetched twice, once per
transfer step at most.

### An entry's hash is the one string on a record that becomes a URL

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/wire.rs
    - core/crates/keepclone-sync/src/blobs.rs
```

The hash travels inside the note's own seal, so the account never chose
it — but any build holding the account's keys did, and `blob_path` puts
it straight into a URL. A URL resolver reads the dots in a path the way a
file system does, so a record naming `../../sync/records/{id}` turns a
blob's `DELETE` into a request against another endpoint of the same
server.

Two guards, because the address enters at two kinds of place.
`wire::blob_path` refuses anything that is not what
`blob_envelope::is_address` describes, as `SyncError::NotABlobAddress`,
so no path is ever built from one; and every read of what the notes name
in `blobs.rs` drops an entry whose hash is not an address, so a misshapen
one is never uploaded, downloaded, counted as missing or owed a delete.
The entry itself stays on the note and the edit that takes it off still
lands — refusing that would leave a note carrying something nobody can
remove.

### The free reads the notes inside the transaction that forgets the rows

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/blobs.rs
    - core/crates/keepclone-sync/src/transfer.rs
```

`blobs::free_unnamed` takes a connection and who walks the notes (the
peer id, the engine's decode counter, the open notes and the kept
copy), and no set of addresses. It looks like
a function that should take the set the pass has already read, and
passing one would be a picture lost: a note that starts naming a
confirmed address after that read would find its bytes gone. A read that
is one write old costs a download when it frees too little, and cannot
be recovered from when it frees too much, so freeing by a set read
outside the transaction is not made inconvenient here — it is made
inexpressible.

**The pass reads what the notes name once, and it is the free that
reads it.** The walk runs inside the free's transaction and comes back
with the count (`blobs::Freed`); the uploads take its addresses and the
downloads its order, most recently updated note first. Between two
steps a command or a record pass may write a note — take a picture off
it, delete it forever — so the plan can be one free old; that costs at
worst one call per address and loses nothing. Each call is decided on
a row read in the step that sends it (the bytes an upload sends, and
whether a delete of the address is owed; what a download is still
owed), and each answer is written in a transaction of its own. A
picture dropped here owes a delete, so its upload is not sent, and one
already out is cancelled
([above](#a-removal-stops-its-pictures-upload)). An upload of a picture
another device's edit dropped owes no delete here (ADR-0014 §5): it is
stored and freed by the next free, or answered 410 once that device's
delete has gone. A download of one no note names is freed the same way.
The
delete itself is its own table (`blob_deletes`), which no transfer step
touches, so it is never left unsent. `tests/application_transfer.rs`
pins each order. Handing the walk out, never in, is what keeps the
property above. It reads the note a shell holds open from the engine's
kept copy (`application-api.md`, "A tick reads the open note from the
kept copy") and every other note from the device's index, inside the same
transaction, decoding only a row the index does not hold yet
([`storage.md`](storage.md#a-derived-table-is-invalidated-by-the-database-never-by-its-writers)):
the index is emptied by the transaction that writes a row, so a read
there is as current as a decode, and a transfer every five seconds
decodes nothing that did not change. The free
tells the account nothing and queues nothing, so a wrong answer there
is never a delete on the account.

A **pending** row is the one whose bytes are the only copy there is, and
it takes a second question before it may go: neither `blob_deletes` nor
`blob_delete_waits` may hold its address. Until the account has answered
that delete the removal is still under way, and the address can be named
again by an edit on its way in; until a waiting note's delete is
answered, that note may come back naming it. Once the delete has been
answered — or none was owed, because no note ever named the address —
nothing can ask for the bytes again and they go with the row. Keeping
them past that point is not caution: it is a
megabyte a device never gets back, since a blob no note names is never
uploaded either.

## Two movers: the core sends an upload, or hands it to the shell

Who carries an upload's bytes is the *mover*, chosen once when a shell
starts the core (ADR-0014 §7, RFC011 d). Every rule stays here either
way: what is owed, when it goes again, and what each answer means.

```text
the core's own   the transfer pass above sends each upload through the
                 engine's Http port. Every shell's default
the shell's      the core hands each owed picture out as an order and reads
                 the answer the shell brings back; a pass frees and
                 downloads and sends no upload
```

```text
CD  where the shell's mover lives

 keepclone-sync  orders.rs          what is owed, the out set, an
                                    answer read by blob_answer and
                                    record_upload, the report, cancels
 keepclone-core  application/       the hand-out points, the file copies,
                   orders.rs        the events, the report and answers
                 application/       Start, let_go, the 401 watch, the
                   session.rs       closed-phase cancel
 bindings        api.rs             start(..., mover)
```

**The order is the core's own `PUT`.** An `UploadOrder` carries the URL,
every header `request()` builds but `Authorization`, the `Authorization`
value as a `SecretString`, the path of a file holding the sealed bytes,
their length, and the native adapter's bounds for an upload of that
length (`RequestBounds::default()`: the connect bound, the headers bound
grown for the length, the body bound), in milliseconds. A test sends the
same owed picture through both movers and finds the two requests equal
(`tests/application_orders.rs`). The mover's contract is on the type:
send it as given, follow no redirect, retry nothing, write neither a
header nor the token anywhere, answer every order once with at most
64 KiB of body.

**An order goes out at three points, and never before the report.**

```yaml
TransferPass:  every owed picture not out, before the pass's first step
an attach:     the Edit that attached it, among that command's events, so
               it reaches the shell before the person can leave the editor
UploadsHeld:   the shell's report after each Start or open; every owed
               picture the shell does not hold, whatever the lifecycle
not at all:    before the report, while the account is full or stopped,
               on leaving the app
```

Owed is what a pass would have sent: a pending row a note names, owing no
delete, not marked too large. The notes are walked only when a pending
row is not out, since a pass asks every five seconds and most of the time
every owed picture is out already or none is.

**The report rebuilds what is out.** One core outlives a Dart engine in
the same process, so a `Start` forgets the out set and hands nothing out
until the shell's next `UploadsHeld`. The report keeps an order held for
a picture still owed and takes its kept answer, cancels one held for a
picture no longer owed, hands out every owed picture the shell does not
hold, and removes every file no order out names. The orders it hands out
are among its events, which the binding posts before the reply, so a
shell that saw none by then holds nothing to send.

**An answer is the pass's own reading.** `UploadAnswered` runs
`blob_answer` and `record_upload` outside any pass, its 410 remembered at
the instant the order went out, and raises what a transfer step raises:
the log's line, the views whose cards moved, the open notes, the status
last. It then writes the transfer's slot as a pass of that one upload
would end it. A test runs every answer — 201, 200, 410, both 413s, 400,
a redirect, 507, 503, 429, 401, 426 and each kind of no answer — under
both movers and finds the same picture, account, log line and status
(`tests/application_orders.rs`). Replied `Done` once written, and also
for an address not out or an answer before the report; refused with no
account open and for a fault in this device's storage. The core reads at
most 64 KiB of an answer's body.

```yaml
507:        the account full, every other order cancelled, and the storage
            read due on the next record pass, which reads it whatever the
            outbox holds (ADR-0035)
401, 426:   the account's state, every order cancelled; a 401 runs the
            server's drop through the session's watch, as a pass's does
the rest:   the picture stays owed and goes at the next hand-out
```

**What cancels an order**, each removing its file: a writing command or a
record step that leaves its picture owing a delete (beside the transfer's
own removal check), a 507, a 401 or 426, the account let go of at a
sign-out or the server's drop, and a `Start` or sign-out with no account
open. The last two raise `UploadsCancelled::Every` and empty the
directory, since a cancel pushed while no isolate listened is lost
(`bindings.md`) and an order exists only from an open account.

**Under the shell's mover the status reads `Uploading` while any order is
out**, and a handed-out picture is still owed wherever an owed picture
counts. The schedule does not wait for orders.

### A clean ending does not clear a failure an upload still owed met

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/transfer.rs
    - core/crates/keepclone-core/src/application/orders.rs
    - core/crates/keepclone-core/src/application/sync.rs
```

Under the core's own mover a picture that failed is sent again in every
pass and fails again, so the transfer's slot keeps saying so. Under the
shell's mover a pass sends no upload, and an order is answered whenever
the shell's sender is done, a pass waiting on a download meanwhile. A
pass that ended `Completed` and wrote it would clear the failure of a
redirect answered while it waited, or of a file copy a full disk
refused, though the picture is still owed and will fail again. Checking
"is an order out" at the pass's end misses both: the answered order is
no longer out, and the refused copy never went out.

So each failing answer, and each copy that could not be written, is kept
against its picture (`SyncState::upload_failures`), and any clean ending
— a pass's `Completed`, another order's 201 — writes the latest of those
whose picture is still owed instead. A picture stored, taken off its
note, deleted or past a full account is owed no more, its failure is
forgotten, and the next clean ending clears the slot, as the core's own
next pass would. The rewrite says what the slot already said, so the
log's run grows and no line is added per pass. A pass's own failure,
unreachable or a 5xx on a download, is written as it is.

### A file copy is renamed into place, never written over

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/orders.rs
```

The same address can be handed out again while the shell's sender still
reads the earlier copy: a `Start` forgets what is out, or a removal and
the next report put it back. Writing the file in place would truncate
it under that reader. The copy is written as `<address>.partial` and
renamed onto `<address>`, so the earlier file stays whole until its last
reader closes it. A crash between the two leaves a `.partial` no order
names, which the next report's sweep removes.

## A horizon copy's pictures are sealed again

When a device behind the horizon forks a note
([`sync.md`](sync.md#only-the-device-behind-the-horizon-forks)), the copy
may not carry the addresses the note that stays carries — ADR-0014 §4:

```text
the arriving checkpoint names it   sealed again under a fresh content
                                   key; the copy names the new address
only this device's edit named it   the copy takes it as it is, and the
                                   reset note never had it
no bytes here, or no key opens     left off the copy, and the copy is
                                   still made: the picture is still on
                                   the note that stays
```

The note that stays is then the picture's only holder, so whatever
takes it off that note deletes it; accepted as rare
([`sync.md`](sync.md#a-note-deleted-for-good-takes-nothing-from-its-copy)).

A shared address would mean that removing the picture from either note
queues the blob's delete (§5) and takes it off both. That is the one
wrong answer in the whole design that costs a picture rather than a
download, which is why `fork.rs` seals rather than copies.

**The copy keeps the order the note had.** The list is the draw order
(ADR-0034), and an entry's place in it is where it was first added, so a
picture taken off and put back under its new address would stand
somewhere else — on a note the user is looking at, the pictures would
change places. `reseal_shared_pictures` writes every entry again instead,
in the order it stood in and each in a commit of its own, so what the
order rests on is the order they were written in rather than which of
them was re-sealed.

**The review that keeps the copy's content moves its pictures, and
seals nothing** (ADR-0014 §4, "a version kept from conflict review").
`KeepCopyContent` puts the copy's pictures on the note and takes them
off the copy in one transaction, so no address is ever named by both,
and queues the delete of every picture only the note had (§5), the one
left off the copy above included
([`application-api.md`](application-api.md#keeping-a-copys-content-is-one-command-and-moves-the-pictures)).

### The re-seal holds the pull page's transaction

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/fork.rs
    - core/crates/keepclone-sync/src/transfer.rs
```

The Dart client in `frontend/` splits every copy into prepare-then-write,
because its transactions are asynchronous, so a seal inside one makes
the database wait. **The core does the opposite**, and a reader coming
from that client should know it is deliberate: the
core's storage is one synchronous connection, there is no second writer
to starve, and splitting it would need a two-phase dance for no gain.

It is not free. The core serves one step of a pass at a time on one
thread, so a keystroke that arrives while the step applying the forking
page runs waits for the whole of it
([`storage.md`](storage.md#what-a-keystroke-waits-for)). Measured by
`a_forked_copys_reseal_holds_the_step_that_applies_its_page` in
`core/crates/keepclone-sync/tests/attachments.rs`: the forking pass
stepped by hand and each step timed, beside the same fork with 64-byte
pictures, on a file as a phone has it and in memory, where there is no
log. It seals tens of megabytes for numbers no assertion reads, so it
is `#[ignore]`d and run by the row
[`doc/toolbox.md`](../../../doc/toolbox.md) carries for it. Release,
median of three, this host at a load of 3 to 5, two runs:

```yaml
what the step applying the page grows by:
                          on a file       in memory
one 3 MiB photo           29-36 ms        19 ms
four 3 MiB photos         243-264 ms      78-81 ms
one picture at the cap    182-229 ms      65-73 ms
four pictures at the cap  766-849 ms      285 ms
```

In memory is the sealing and the writes alone, about 7 ms per MiB and
linear in bytes. On a file the step also pays SQLite's own checkpoint:
a log past a thousand pages (4 MiB) is copied into the database inside
the commit that took it past, so a step writing more than that pays for
copying it. The arm shows where: in the cells over 4 MiB the pass's
ending step stops growing. How much comes only from a probe by hand
that no toolbox row re-runs — `wal_autocheckpoint = 0` added to
`Storage::open`, never committed — and two runs of it disagree by about
half: 3 to 9 ms per MiB across cells, and for one picture at the cap
the step grew by 90 or 97 ms with it off, about 50 to 90 ms less than
with it on. One 3 MiB photo stays under the threshold, so its copy is
paid at the pass's end instead, 16 to 33 ms across runs of the arm.

**So one photo is under 50 ms and anything larger is far over it.**
That bar is half the 100 ms at which an answer stops reading as
immediate. The editor draws a character without waiting for the core,
so what comes late is its save and any automatic change, not the
character. It happens only on a fork: a device back after the horizon,
or a note deleted for good elsewhere while this device still owed it an
edit. That is rare, and the cost is recorded rather than lifted here.

**What would lift it is splitting the re-seal across steps**: each
picture opened and sealed again in a step of its own before the page
applies. That changes the pass's steps and gives up the fork's single
transaction (ADR-0014 §4; ADR-0038, "Every guarantee stands on one
transaction"), so it is a design of its own. A step per picture is not
enough on its own either: one picture at the cap is 65 ms of sealing
alone, and on a file its write crosses SQLite's threshold.

**Neither a second connection nor a prepare-then-write inside one step
lifts it.** A keystroke is a write, and it waits for the step on the
core's one thread, not for a lock: a connection for reads frees no
write, a thread with a connection of its own is what ADR-0038 rejects,
and the browser refuses a second connection
([`storage.md`](storage.md#what-a-keystroke-waits-for)). Sealing before
the transaction opens, inside the same step, moves the work and not the
wait: the keystroke still waits for the step to return.

## The live tests

`core/crates/keepclone-core/tests/live_attachments.rs`, `#[ignore]`d and
run against a backend of your own — never the machine-wide stack. It
fails rather than passing vacuously when `KEEPCLONE_SERVER_URL` is
unset, the row in [`doc/toolbox.md`](../../../doc/toolbox.md) says how to
bring one up, and [`sync.md`](sync.md#the-live-tests) says why the live
tests exist at all.

What only a real server can settle: a picture attached on one device
opened on a second, a removal that deletes it on the account, and an
upload to a deleted address answered `blob_deleted`. Each of them is a
status the fake server imitates and none of them asks the server to have
read a byte of a blob (ADR-0001). One more drives the parked transfer
against the wire, where a fake answers the moment it is polled: a
picture goes up from one session and comes down on another, each call
spawned on a `LocalSet` as the phone's loop spawns it, and a keystroke
is answered while each call is out.
