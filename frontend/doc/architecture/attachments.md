# Attachments on the client

What turns bytes into something a note can point at: sealing them, keeping
them on the device, getting them to the server beside the record flush,
fetching one back when something is about to draw it or once it has turned
up, and deleting one when a picture comes off a note. Nothing in the
pipeline knows what a note is — an attachment goes in as bytes and comes back
as an address; which addresses go is decided by the notes domain.

The decisions are
[ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
(content-addressed blobs, one note per attachment, explicit deletion) and
[ADR-0034](../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md)
(where a note points at one). The framing is specified in
[`doc/encryption.md`](../../../doc/encryption.md), because another client has
to reproduce it byte for byte.

## Three seams, in `sync/`, and the pass that drives them

```text
BlobEnvelope         plaintext ⇄ the uploaded byte string. Knows the keyring
                     and the framing; knows nothing about storage or the
                     network.
BlobStore            the bytes and the row about them, the deletes owed, what
                     the account has said is deleted, and the addresses wanted
                     again with when to ask. Knows the `blobs` and
                     `pending_blob_deletes` tables and the BlobBytes port;
                     knows nothing about crypto or the wire. One for the whole
                     app.
BlobService          attach, open, copyHeld, upload, fetchWanted,
                     deletePending. The only thing holding all three, and the
                     only one the rest of the app calls. One per session.
AttachmentTransfers  one pass of uploads, then wanted downloads, beside the
                     record flush. Asks which pending blobs a record names;
                     does none of the work. One per session, on SyncActive.
UnnamedBlobDrop      once per launch, before anything can seal: the pending
                     blobs nothing names leave the device.
```

**Sync's, and not a slice of its own.** It adds no edge to the registry: the
per-session stack an upload needs is already here — the `ApiClient` carrying
the token, the keyring, the scheduler that drives a flush. The asymmetry with
the backend's `attachment/` slice is honest: there a blob is a table with its
own key and its own URL space, here it is the same session, the same keyring
and the same scheduler as a record.

**`SyncCodec` is untouched, and nothing is extracted over the two.** A record
envelope is a JSON string in a text column; a blob is a byte body at a
content address. What they share is the key hierarchy, which is `CryptoSuite`
and already shared — a common abstraction would have to be generic in its
encoding, which is the whole of what differs.

## Every attach is a blob of its own

`attach` seals every time, under a fresh content key, so the same image
attached to two notes — or twice to one — is two blobs at two addresses. An
attachment belongs to exactly one note
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§4): removing it from one note, or deleting that note, can never reach a
picture the user still sees on another. The `blobs` table holds nothing but
the address, the size and the two instants.

## Two orderings

**The bytes go in before the row.** An orphaned byte string is harmless —
nothing reads it, and the next store at that address overwrites it — where a
row whose bytes are absent is an index that lies, and everything downstream
trusts the row. `BlobStore` is the only writer of the pair, which is what
makes that a property rather than a convention.

**A file is written beside its address and renamed onto it.** A rename within
a directory is atomic, so a process killed mid-write leaves a `.part` nothing
can read rather than a truncated file that looks whole.

## Where the bytes live

Files under a directory of their own, beside `keepclone.sqlite` — not in a
cache directory, because a blob this device attached and has not delivered is
the only copy there is and a platform may empty a cache whenever it likes.

They are reached through the `BlobBytes` port. Its first payer is a unit
test, which holds blobs in a map and never touches a filesystem; an IndexedDB
implementation is where it would go if the local database ever grew one.
`path_provider` is asked in `main.dart` only — which directory this
installation writes to is the composition root's answer, and a slice with an
opinion about it would be a second one.

**Nothing evicts a blob a note names.** A blob leaves this device when this
device deletes it ([below](#deleting-is-an-act)), and in no other way. The
bytes of a picture another device deleted, which this device fetched before
the edit arrived, stay after that edit is applied: freeing what no note names
is the other half of keeping every attachment on the device, which is later
work, and until then those bytes are a cost this unshipped client accepts.

## Transfers beside the flush

```text
SD  one scheduler tick
tick ─┬▶ SyncEngine.flush          (unless one is in flight)
      │    deletes, replay, pull, gate, push, purges
      └▶ AttachmentTransfers.run   (unless one is in flight)
           uploads:  pending ∩ named by a note, oldest first
           wanted:   addresses whose wait is over -> GET
```

**A note is pushed as soon as it is written, and its bytes follow on a pass
of their own**
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§6-§7). Each has its own in-flight guard in the scheduler, so a tick during a
ten-megabyte upload still runs the flush that pushes the edit typed
meanwhile; "Sync now" starts both. Deletes are the one blob step that stays
in the flush, first, for the reason [below](#deleting-is-an-act).

**Only a blob some note names is uploaded.** The pass asks the record
gateway which pending addresses a record names
(`RecordGateway.addressesNamedAmong` → `RecordHandler.addressesNamedAmong`,
answered by the notes domain from `note_attachments`, trashed notes
included). A pending blob nothing names is skipped and stays pending: the
picker seals before it writes the entry, and a copy seals before the
transaction that names its pictures, so a blob unnamed now is usually one
about to be named. One whose process died in between is dropped at the next
launch ([below](#a-picture-no-note-row-names-can-still-be-the-only-copy-a-queued-branch-needs)).

A blob stays in the pending set until the server confirms it — until that
moment this device holds the only copy.

```yaml
unreachable / 5xx / timeout: >-
  The row stays pending and the pass stops: nothing else in the set will get
  through either. Being offline is an expected state here, not an error to
  surface, and a transfer never changes what the shell says about sync's
  health.
hash_mismatch: >-
  This build sealed or hashed wrongly. Logged severe, row left pending and
  the pass goes on: a fixed build heals it, where dropping the row would
  lose the only copy.
blob_too_large: >-
  A deployment whose ceiling is below what `attach` refuses against. Handled
  the same way, and for the same reason.
blob_deleted: >-
  Another device removed the picture while this device still owed its bytes,
  which a note pushed before them makes possible. The debt goes, the address
  is remembered as deleted -- which leaves the picture out of what is drawn
  -- and the bytes stay until freeing what no note names does it (F086).
a refused session: >-
  Not about a blob at all. It ends the pass, having already been reported to
  whoever owns the session by `ApiClient`.
```

**It says uploading while it uploads.** The pass reports `uploading` once it
has a named blob to send and `idle` when its uploads end, on a source of its
own in the status tracker, so a flush that ends mid-upload does not settle the
icon ([`sync-status.md`](sync-status.md)). Downloads report nothing.

**Leaving the foreground starts no transfer and waits for none**
(`SyncModule.deliverOnTheWayOut` asks the scheduler to flush only): its
window is for the edit. **Releasing a stack cancels the pass** rather than
waiting for it: a cancelled pass writes nothing to the store once it has seen
the cancel, closing the client aborts the request it is making, and the abort
is not logged as a failure. An upload cut off either way stays pending and
goes again later. Signing out warns about pending uploads a note names
(`SyncModule.pendingUploadCount`), because every other device already holds
that note and only this one holds the picture.

## Fetching one back

`open` reads local bytes first and downloads only what something is about to
draw.

Arriving bytes are **hashed against the address they came from before any key
is tried**, and nothing is kept until they have both hashed and opened. The
ways it can fail are distinct on purpose: `BlobDeleted` (a device deleted
it), `BlobNotYetStored` (the account holds nothing there yet),
`BlobAddressMismatch` (these are not the bytes that address names),
`BlobEnvelopeException` (not a blob this build reads) and
`DecryptionFailure` (no key on this device opens them — the wrong key for
an epoch, or an epoch this keyring does not hold yet — which a keyring
arriving later would fix).

**A closed service keeps nothing it downloads.** A drawing fetches outside
the flush and the transfer pass, so signing out can neither cancel it nor
wait for it, and bytes that arrived just before the client closed would be
stored after the database was emptied. Signing out's cut-off calls
`BlobService.close`, which waits for a store already under way and makes
every later `open` hand its picture back without keeping it
([`auth.md`](auth.md#signing-out)).

**A 404 is "not yet", never "gone".** A note reaches a sibling before its
bytes reach the account, so `open` makes the address **wanted**
(`BlobStore.want`) and the tile draws the reserved space. Each transfer pass
asks again for the wanted addresses whose wait is over
(`BlobService.fetchWanted`): the first wait is five seconds, each "not yet"
doubles it, and it stops growing at five minutes. The set lives in memory, so
a launch starts every address over, and "Sync now" makes every one due at
once. There is nothing to wait on but time: an upload carries no sequence.

```yaml
not yet:            asked again later, the wait doubled
deleted:            remembered, and left out of what is drawn
arrived and opens:  kept, and announced (BlobStore.arrivals)
arrived, not these bytes or not a blob:
                    announced and not kept; the drawing fetches again and
                    meets the error itself
arrived, no key opens it:
                    no longer wanted, nothing announced: the account has the
                    bytes and the grey box is already right
```

A tile hears its own address announced and loads again
([`attachment-grid.md`](attachment-grid.md#a-failed-image-load-is-never-retried-not-even-by-a-new-widget)).
Only what a drawing asked for is ever wanted; keeping every picture a note
names is F086, which widens this set rather than adding a second one.

**"Deleted" is asked once per address per process.** The transport tells
`blob_deleted` apart from `blob_not_found` and `open` remembers the first in
`BlobStore`, so a redraw of the same picture is told again without a
download, and the notes read models leave the picture out from then on
([below](#a-drawn-attachment-list-is-not-the-notes-list)). A restart asks once
more; a table would need a rule for when a row may go, and a deleted address
never stops being one.

## The bound on a blob call

A blob call swaps its timeout for `blobBodyTimeout` on the phase that carries
the bytes — which is not the same phase for an upload as for a download, and
is the surprise written up in
[`sync-scheduler.md`](sync-scheduler.md#an-upload-spends-its-bytes-before-the-headers-not-after-them).
`api_timeouts.dart` carries the number and what it costs.

## Where the bytes come in

A picture reaches this pipeline from the note editor's add sheet — **Take
photo** or **Add image** — and everything between the tap and `attach` is the
notes slice's.

```text
NoteImageSource    notes/domain  the port: pickFromGallery() answers a list,
                                 takePhoto() one or nothing. Bytes, never
                                 files, and a declined permission arrives as
                                 this project's own ImageSourceDenied.
DeviceImageSource  notes/data    the adapter, and the one file in the tree
                                 that names `image_picker`.
AttachableImage    notes/domain  the describer: size, then type, then
                                 dimensions, or ImageRefused with a reason.
```

**The plugin stays behind the port** so that no `XFile` and no
`PlatformException` reaches a screen or a service, and so that a declined
permission is a case the domain declares rather than a string code a widget
has to recognise. It is also what makes the refusal testable at all: a
modern Android device asks for no permission to open its system photo picker,
so "the user said no" is a state only a fake can put the app in.

**The describer's order is the design.** Size first, against
`BlobService.maxPlaintextBytes` and never a second copy of the number, so
forty megabytes are never handed to a decoder. Then the type, **sniffed from
the leading bytes** rather than believed from what the device called the
file — the answer travels on the record and a sibling device reads it, and
Android's declared type is wrong often enough to matter. Then the width and
height, which ADR-0034 requires of every `image/` entry and which double as
proof that the bytes decode: a picture the engine cannot measure is one the
list cannot lay out, and it is refused here rather than becoming a reference
every device shows as a broken tile.

### `image_picker` throws where there is no camera, instead of answering null

```yaml
trap:
  binds:
    - frontend/lib/notes/data/**
    - frontend/lib/notes/presentation/note_editor/**
```

A pick the user backs out of answers null, and a pick the platform cannot
make does not: on Linux, Windows and macOS the plugin delegates
`ImageSource.camera` to a `cameraDelegate` that nobody sets, and the platform
interface throws a `StateError` instead. The two look alike from the call
site and are not, which is why **Take photo** is left out of the add sheet
altogether where there is no camera rather than offered and allowed to fail.

What answers "is there a camera" is `defaultTargetPlatform`, not the
plugin's own `supportsImageSource`: that one says yes on the web, where the
camera is an `accept`/`capture` hint a desktop browser quietly turns back
into a file chooser. `defaultTargetPlatform` reports the *host* there, so a
phone browser keeps the entry and a desktop browser does not — which is what
each of them actually does.

Nothing is re-encoded in the app. The picker is asked for a bounded copy
instead (2560px, quality 88), which Android honours — and which is also what
turns a HEIC the gallery offers into something Flutter can draw. What comes
back out of that is not knowable in advance, which is the second reason
nothing downstream trusts a declared type. The desktops ignore the bound and
hand the file over as it is, which is what the cap is for.

**A refusal costs the note nothing, and costs the pictures beside it
nothing.** It happens before a byte is sealed, written or referenced, and
each picture in a multi-picture pick is judged on its own
(`notes/presentation/note_editor/attach_pictures.dart`), so one screenshot in
a format this client cannot draw still leaves the other four on the note.

## What now points at one

A note names the blobs it holds in an `attachments` list on its own record,
and `NoteService.attach` / `detach` are what put an entry on a note and take
one off. A detach deletes the blob: it is the last entry naming it, so the
same transaction queues its delete ([below](#deleting-is-an-act)). The shape
of an entry and what makes one refusable are
[`records.md`](../../../doc/architecture/records.md#attachments).

**A note goes out ahead of its bytes.** The outbox gate has no reason about
attachments ([`outbox-gate.md`](outbox-gate.md)): a note naming a pending
picture is pushed on the next flush, and the picture follows on the transfer
pass. On the device that attached it, its tile wears a small mark until the
server confirms the bytes ([`attachment-grid.md`](attachment-grid.md)).

### A picture no note row names can still be the only copy a queued branch needs

```yaml
trap:
  binds:
    - frontend/lib/sync/domain/unnamed_blob_drop.dart
    - frontend/lib/sync/domain/attachment_transfers.dart
    - frontend/lib/sync/domain/record_handler.dart
    - frontend/lib/sync/domain/record_gateway.dart
    - frontend/lib/app.dart
```

**"Named" means two things here, and the launch drop needs the wider
one.** On the fork path the pull applies the account's version over the note
before the gate finds the fork, so a picture only the local edit named is
pending and on no `note_attachments` row — the queued outbox row's payload is
the only thing naming it, until resolving the fork gives it to a copy. A
resolution that fails leaves that branch held as `conflict`, across restarts.

```yaml
the upload pass:  named by a note row (addressesNamedAmong). Skipping a
                  branch-only picture costs a later upload once the copy
                  names it; uploading one a retry then discards would leave
                  bytes on the account nothing names
the launch drop:  named by a note row OR a queued row's payload (blobsIn,
                  decoded per row). A queued row that cannot be read keeps
                  every blob, because dropping on a guess deletes the only
                  copy
```

`UnnamedBlobDrop` asks both inside one transaction and forgets the rows
there, so no write can name an address between the answer and the drop; the
bytes go once it has committed. **It starts in `App.initState`, after the
modules have registered their record handlers, and `SyncModule` assembles no
session until it has finished** — only a `BlobService` can seal, and a
session's stack is what builds one. So every blob the drop reads as pending
was sealed by an earlier process, and nothing this process seals can be in
what it drops. That is held by the module waiting on the drop's future, not
by the first tick being five seconds away: a flush at launch could otherwise
make a fork's `prepareFork` seal a copy's picture that the drop deletes
before the copy names it. It cannot run in `main.dart`: nothing there can ask
a record what it names. The post-frame `releaseHeldVersions`, which seals
copies, waits for it too.

## A copy gets pictures of its own

Four paths make a note out of another note's content, and none of them may
leave an address named by two notes (ADR-0014 §4):

```yaml
fork: >-
  the outbox gate's conflict copy. The note keeps the account's version; a
  picture that version names is sealed again for the copy, and a picture
  only the local edit named moves to it
held_release: >-
  the copy a closing editor, or the launch, makes when a held version is
  released. The same, with the held version as the note that stays
restore: >-
  the rejoin pass keeping an edit of a note the account deleted. Every
  picture is sealed again, and a branch that is itself a trashing is given
  no copy at all
keep_mine: >-
  conflict review. The kept note takes the copy's addresses as they are and
  the trashed copy names none: nothing is sealed, and neither bytes nor a
  session are needed
```

`BlobService.copyHeld` is the seal: it opens the bytes this device holds at
an address and attaches them as a new blob. It **never reaches the
transport** — a copy is made inside the record flush, and a download there
would hold every queued edit behind it — so no bytes, bytes that will not
open, or nobody signed in all answer null, and `NoteService._ownAttachments`
leaves that picture off. The copy is still made; the picture is still on the
note that stays.

### A copy's pictures are decided before the transaction that writes it, and the resolution writes what it is handed

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/note_service.dart
    - frontend/lib/notes/domain/note_record_handler.dart
    - frontend/lib/sync/domain/record_handler.dart
    - frontend/lib/sync/domain/sync_engine.dart
    - frontend/lib/sync/domain/rejoin_reconciler.dart
```

Every copy is written inside a transaction that has to stay whole — the
gate's resolve and discard, the rejoin pass's resolve, forget and mark — and
sealing a picture is up to 10 MiB of work. Inside that transaction the
database waits for all of it; after it, the rejoin pass has already
forgotten the note whose bytes the seal needed. So each path is split in
two:

```text
path          prepared, outside any transaction     then written, as handed
fork          RecordHandler.prepareFork             SyncEngine._resolveFork
                (NoteRecordHandler, by gateway)       -> resolveFork -> keepBoth
restore       RecordHandler.prepareDeleted          RejoinReconciler.run
                (NoteRecordHandler: the trashing      -> resolveDeleted
                 rule, then every picture)
held_release  NoteService.endSession, before the    NoteService._release
              note stops being open;
              releaseHeldVersions
```

Two ways to get it wrong, and neither shows in a test that calls the
service directly. **Sealing from inside a resolution** — `keepBoth`,
`resolveDeleted`, `_writeConflictCopy`, `_release`'s body — holds the
database, and `_ownAttachments` refuses with a `StateError` when a
transaction is open. **Resolving the row as it was frozen** rather than the
payload `prepareFork` returned gives the copy the original's addresses, and
every test that hands `keepBoth` a snapshot still passes; only a test
through the gate that compares the two notes' addresses sees it
(`outbox_gate_test.dart`, "a forked edit holding pictures").

Nothing is checked again inside the transaction, and nothing needs to be.
The flush is serial, and a local edit only adds addresses it sealed itself,
so nothing in the gap can make the note that stays name an address the copy
took over. A newer version arriving while a release seals is held, because
the note already holds one
([`editor.md`](editor.md#a-hold-outlives-its-session-so-whether-a-note-is-open-does-not-decide-whether-a-version-applies)),
and it cannot name one either: a version is written over the one before it.

**Three other places to seal were weighed, and each lost:**

```yaml
inside_the_transaction_that_writes_the_copy: >-
  the database would wait for every seal, up to 10 MiB a picture
after_the_transaction_that_writes_the_copy: >-
  a restore forgets the deleted note in that same transaction, and
  forgetting a note deletes the blobs it names (ADR-0014 §5), so the bytes
  the seal needs would be gone
later_on_the_attachment_loop: >-
  a durable list of what each copy is owed, a second version of the copy
  once the seal is done, and an order against the deletes that loop also
  runs (ADR-0014 r11), all for a picture that is still on the note that
  stays
```

## Deleting is an act

Nothing works out afterwards that a blob is named by no note. Two acts delete
blobs ([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§5), both of them this device's own:

```yaml
a_write_drops_an_entry: >-
  a local write takes an entry off a note's list and does not move it to
  another note. Detaching a picture -- the viewer's delete, after "Delete
  this image?" -- and keep mine, which writes the copy's pictures over the
  original's, so a picture only the original had drops and goes nowhere
a_note_leaves_the_device: >-
  NoteService.forget, whichever way it is reached: a tombstone pulled from
  another device, a purge this device sent (delete forever, the trash
  window), or the rejoin pass. Every device that forgets the note may queue
  the same deletes; the server answers a repeat as it answered the first
not_an_act: >-
  applying a version from the account, releasing a held one, writing a copy
  (fork, restore, keep both), trashing and restoring. The device that removed
  a picture owes its delete; one that merely hears of it deletes nothing,
  locally or on the server
```

```text
SD  a picture removed on this device
viewer         EditorSession   NoteService (one transaction)      next flush: step one      server
 Delete this ─▶ detachBlob ──▶ removeAttachment, markDirty
 image? Delete                 _deleteDropped({h})
                                 h named by any note? no
                                 -> pending_blob_deletes += h
                                 -> blobs row h forgotten
                                                                  blobs row h, bytes h removed
                                                                  DELETE h ─────────────────▶ 204
                                                                  ledger row h forgotten
                                                                  ... pull, gate, push the edit
```

**The rule is one helper, `NoteService._deleteDropped`.** An act reads the
addresses it may drop before it writes, and hands them over inside the same
transaction once it has written; the helper queues every one that no note
names by then, trashed notes included (`NoteRepository.namedAmong`). "Moved"
needs no bookkeeping: keep mine asks over both notes' addresses after both
are written, when a picture that moved is on the original and one only the
original had is on neither. The helper takes no flag saying whose act it is —
a caller that seems to need one is applying a version.

**Queued in the transaction, sent by the flush.** `BlobStore.queueDelete`
writes `pending_blob_deletes` and forgets the `blobs` row, and nothing else —
bytes and the network are not things a transaction waits on. Forgetting the
row is what takes a picture removed before it was delivered out of the
pending set in the same commit, so its bytes are never uploaded. If its
upload was already out, either order ends as a marker: a `PUT` landing first
is deleted by the `DELETE`, and a `DELETE` landing first makes the `PUT`
answer `blob_deleted`, which forgets a row that is already gone. A table of
its own rather than the purge ledger, which is keyed by record and `seq`; an
address is neither.

**The flush sends them first** (`BlobService.deletePending`, wired as
`SyncEngine`'s `deliverBlobDeletes`), and not the transfer pass: on an
account at its limit the push of the edit adds a version, so the room has to
be free before it, and two passes side by side could not keep that order
([`sync-engine.md`](sync-engine.md)). Each address in turn loses its row and
its bytes, is sent, and is settled; the server answers 204 for every address,
so a request that came back is a delete done. Unreachable, a timeout or a 5xx
stop the pass with the rest queued; a refused session ends the flush.

**A queued delete is the one piece of work nothing sends again once it is
lost**, and its bytes count against the account for good. Signing out
therefore warns about queued deletes as it warns about unsent edits
(`SyncModule.queuedBlobDeleteCount`), while `SyncStatus` and its badge count
edits only.

**The rejoin pass is not undone by this.** It seals a restored copy's
pictures from the deleted note's bytes before its transaction, and the
transaction that writes the copy forgets the note, which only queues the
deletes — a later flush sends them, long after the seal had its bytes.

### A drawn attachment list is not the note's list

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/note_service.dart
    - frontend/lib/notes/domain/editor_session.dart
    - frontend/lib/notes/presentation/note_editor/**
    - frontend/lib/notes/presentation/attachments/**
```

Once the account has said a picture is deleted, `NoteService.watchNotes`,
`watchTrash`, `listItem` and `watchAttachments` leave it out, and emit again
when another answer arrives — so a card, the editor's grid and the viewer lay
out without it. The entry is still on the note: this device did not remove the
picture, and the edit that did has not arrived yet.

So **no write may build an attachment list from what is drawn**:
`NoteListItem.attachments`, `EditorSession.attachments`, or anything read off
those watches. A save assembled from them would drop the filtered entry, and
the drop rule would then queue a delete nobody chose — harmless for an address
already deleted, and exactly as silent for a picture a bug filtered out.
Every write in `NoteService` reads the list from the table (`snapshot`,
`attachmentsOf`, `removeAttachment`, `attachmentCount`), and a new one has to
as well.

## What draws one

A note's pictures are a collage above its title, on the card and in the
editor alike, laid out from the dimensions on the record and never from a
byte — so a card reserves its space before anything is fetched, which is what
this pipeline's laziness is for. `BlobImage` is the one door from a screen to
`open`, keyed on the blob's address so Flutter's own `ImageCache` decodes each
picture once for every surface showing it — which is also why a picture that
arrives later has to evict that key before anything draws it. The row rule, the states of a
tile and the viewer are
[`attachment-grid.md`](attachment-grid.md).

## What is not here

A picture is the only thing a note can be given from a screen. A drawing
canvas and an audio recorder are each their own task, and so is redrawing a
picked photograph as a tile while its seal is still running — until that
lands, several pictures in a row appear one at a time with nothing else on
screen saying so. The whole body is buffered in both directions — 10 MiB of
Dart heap each way — which is the same cost the server accepts for `bytea`,
and streaming is a change to `ApiClient`'s shape rather than to this
pipeline's.
