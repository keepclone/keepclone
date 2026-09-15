# Attachments on the client

What turns bytes into something a note can point at: sealing them, keeping
them on the device, getting them to the server beside the record flush,
fetching back every picture a note names, letting go of the ones no note
names any more, and deleting one when a picture comes off a note. Nothing in
the pipeline knows what a note is — an attachment goes in as bytes and comes
back as an address; which addresses matter, and in what order, is decided by
the notes domain.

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
                     the account has said is deleted, what arrived and did
                     not hash, and the addresses wanted again with when to
                     ask. Serialises a store and a removal of one address.
                     Knows the `blobs` and `pending_blob_deletes` tables and
                     the BlobBytes port; knows nothing about crypto or the
                     wire. One for the whole app.
BlobService          attach, open, copyHeld, upload, fetch, deletePending.
                     The only thing holding all three, and the only one the
                     rest of the app calls. One per session.
AttachmentTransfers  one pass beside the record flush: the free, then one
                     blob at a time, picking again before each. Asks the
                     records which blobs they name and in what order; does
                     none of the work. One per session, on SyncActive.
UnnamedBlobFree      the start of every pass: the confirmed blobs no record
                     names leave the device. Sends nothing.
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

On a device, files under a directory of their own, beside
`keepclone.sqlite` — not in a cache directory, because a blob this device
attached and has not delivered is the only copy there is and a platform may
empty a cache whenever it likes. In a browser, a row per address in
`blob_contents`, a table of the same drift database, because a browser has no
filesystem and one storage was what was decided for it
([ADR-0037](../../../doc/adr/0037-web-is-a-supported-target.md) §3).

```text
OD  a blob on each platform
address 64-hex ─┬─ device ─▶ blobs row (the index) + <support>/blobs/<address>
                └─ browser ▶ blobs row (the index) + blob_contents row (bytes)
```

Both are reached through the `BlobBytes` port — `FileBlobBytes` and
`DatabaseBlobBytes` — and nothing above it is told which it has. The port's
first payer was a unit test, which holds blobs in a map and never touches a
filesystem; the second is this, which is why `DatabaseBlobBytes` is proved on
the VM over an in-memory database rather than in a browser. Which
implementation a build gets is resolved once, in `platform_storage.dart`
beside `main.dart`: what the platform can offer is the composition root's
answer, and a slice with an opinion about it would be a second one.

The free and the delete are the same code on both, because they go through
the port: a freed blob loses its row in `blobs` and its bytes, wherever those
were.

**The device holds what its notes name, and nothing else**
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§8). Every picture a note names is downloaded without anything having to
draw it, and a blob no note names any more leaves: when this device deletes
it ([below](#deleting-is-an-act)), and when the transfer pass frees a
confirmed blob another device's edit took off its note
([below](#the-free-lets-go-of-what-no-note-names)). A blob waiting to upload
is never freed. **The web build keeps the second half only**: browser storage
is bounded and can be evicted, so it downloads what something draws, and
frees as every build does (`keepsEveryAttachment`, `app.dart`).

The full copy is what a local backup or a restore starts from, and is not a
restore on its own: a device must never upload into an account that came
back empty.

## Transfers beside the flush

```text
SD  one scheduler tick
tick ─┬▶ SyncEngine.flush          (unless one is in flight)
      │    deletes, replay, fetchFirst, pull, gate, push, purges
      └▶ AttachmentTransfers.run   (unless one is in flight)
           free:   confirmed rows no record names -> forgotten, bytes after
           read:   what the notes name and this device does not hold, newest
                   note first, once; publish how many
           loop, picking again before each blob, until nothing is due:
             1. upload    a pending blob a record names, oldest first, not
                          refused as too large; none while the account is
                          full
             2. wanted    an address whose wait is over         -> GET
             3. backlog   the read, less what is deleted, refused
                          or waiting   -> GET   (not on web; only once this
                          session's pull reached the end of the log; for
                          backlogSlice)
```

**A note is pushed as soon as it is written, and its bytes follow on a pass
of their own**
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§6-§7). Each has its own in-flight guard in the scheduler, so a tick during a
ten-megabyte upload still runs the flush that pushes the edit typed
meanwhile; "Sync now" starts both. Deletes are the one blob step that stays
in the flush, first, for the reason [below](#deleting-is-an-act).

**Notes come first, then recent work, then the backlog.** On a first sync the
flush lists the notes and the pass starts on the pictures only once this
session's pull has read the account's log to its end
(`SyncEngine.reachedEndOfLog`), so a new phone shows its notes before it
spends the network on what they name. An upload and an address something is
waiting on are not held back by that: someone attached, or is looking. The
pass asks again before every blob, so a picture attached, or one a tile finds
missing, goes before the next download nobody asked for.

**A pass downloads unasked for a slice, and ends.** The names it reads are
read once, so after `AttachmentTransfers.backlogSlice` of downloading the
pass ends and the next tick's pass reads them again: names, and the free, are
at most a slice stale. A picture somebody is looking at does not wait for
that — its tile fetches it, or makes it wanted and it goes at step 2 — so the
slice only delays pictures nobody is viewing. One pass that ran the whole
backlog would download pictures a sibling removed meanwhile, and free
nothing, for as long as a first sync takes.

**Only a blob some record names is uploaded.** The pass asks the record
gateway which pending addresses a record names
(`RecordGateway.addressesNamedAmong` → `RecordHandler.addressesNamedAmong`,
answered by the notes domain from `note_attachments`, trashed notes
included, and from the versions held for notes being typed into). A pending
blob nothing names is skipped and stays pending: the
picker seals before it writes the entry, and a copy seals before the
transaction that names its pictures, so a blob unnamed now is usually one
about to be named. One whose process died in between is dropped at the next
launch ([below](#a-picture-no-note-row-names-can-still-be-the-only-copy-a-queued-branch-needs)).

A blob stays in the pending set until the server confirms it — until that
moment this device holds the only copy.

```yaml
unreachable / 5xx / 429 / timeout: >-
  The row stays pending and this pass sends no more: nothing else in the set
  will get through either. Its downloads still get their turn, as they did
  when a pass uploaded first and downloaded after. Being offline is an
  expected state here, not an error to surface, and a transfer never changes
  what the shell says about sync's health.
account_full (507): >-
  The row stays pending, the account becomes full, and this pass sends no
  more -- nor does any pass or flush until there is room (below).
hash_mismatch: >-
  This build sealed or hashed wrongly. Logged severe, row left pending and
  the pass goes on: a fixed build heals it, where dropping the row would
  lose the only copy.
blob_too_large (413): >-
  A deployment whose per-blob limit is below what `attach` refuses against.
  The row stays pending and is marked, the pass goes on to the next blob, and
  no pass sends it again on its own (below).
blob_deleted: >-
  Another device removed the picture while this device still owed its bytes,
  which a note pushed before them makes possible. The debt goes, the address
  is remembered as deleted -- which leaves the picture out of what is drawn
  -- and the row stays out of the pending set, so the free takes the bytes
  once the edit that removed the picture arrives
  (BlobStore.settleDeletedUpload). Forgetting the row would leave bytes the
  free never finds, since it frees rows.
a refused session: >-
  Not about a blob at all. It ends the pass, having already been reported to
  whoever owns the session by `ApiClient`.
```

**It says uploading while it uploads.** The pass reports `uploading` once it
has a named blob to send and `idle` when its uploads end, on a source of its
own in the status tracker, so a flush that ends mid-upload does not settle the
icon ([`sync-status.md`](sync-status.md)). **Downloads report nothing**: a
first sync would pulse for an hour.

**The sync screen counts what is missing instead.** Each pass publishes how
many pictures the notes name that this device holds no bytes for, and lowers
it as it keeps each one (`SyncModule.attachmentsNotOnDevice`); the screen
says "N pictures are not on this device yet" while that is above zero, which
answers "can I go offline now". A count and not bytes, because an attachment
entry carries no size. Not a field on `SyncStatus`, which is compared by
value and fixed by ADR-0032, and null — so nothing is said — with no session
and on the web.

**Leaving the foreground starts no transfer and waits for none**
(`SyncModule.deliverOnTheWayOut` asks the scheduler to flush only): its
window is for the edit. **Releasing a stack cancels the pass** rather than
waiting for it: a cancelled pass writes nothing to the store once it has seen
the cancel, closing the client aborts the request it is making, and the abort
is not logged as a failure. An upload cut off either way stays pending and
goes again later. Signing out warns about pending uploads a note names
(`SyncModule.pendingUploadCount`), because every other device already holds
that note and only this one holds the picture.

## A full account and a picture too large

**A full account pauses what adds, and a picture too large waits for the
user.** Neither is a failure of the note: the note naming the picture went
out as soon as it was written, and neither changes the health the shell
reports for a transfer
([ADR-0028](../../../doc/adr/0028-outbox-gate.md) §3,
[ADR-0035](../../../doc/adr/0035-an-accounts-storage-is-bounded.md)).

**A full account is one state, shared with the flush.** `AttachmentTransfers`
and `SyncEngine` are handed the session's one `AccountStorage`. A 507
`account_full` on an upload makes it full, exactly as a push refused the same
way does ([`sync-engine.md`](sync-engine.md#a-full-account-pauses-the-push-and-nothing-else)),
and while it is full the pass picks no upload — its downloads carry on. When
storage finds room, what waited goes up on the next pass without anybody
asking. `BlobService.upload` holds no account state: it tells the pass, which
tells the storage.

**Too large is a column, not a set in memory.** `blobs.refused_too_large_at`
is written by `BlobStore.markTooLarge` when the server answers
`blob_too_large`, and the transfer pass skips every row that carries it. The
row stays pending, so **the pending set keeps its meaning**: the launch drop
still drops it when no note names it, signing out still counts it, and
removing the picture still takes the row with it. Only the pass's choice of
upload looks at the column — a tick's pass and a launch never send the
picture again, where a set in memory would send up to ten megabytes once per
launch.

**"Sync now" clears every mark once** (`AttachmentTransfers.retryTooLargeOnce`,
through `BlobStore.clearTooLarge`), taken by the next pass to start before
it picks its first upload. A server whose per-blob limit an admin raised takes
the picture; one that still refuses marks it again. One refused upload per
tap, and the only way back other than deleting the picture.

**What the user sees** is on the picture and on the sync screen, never on the
sync icon: the tile's mark says the picture is waiting for space or is too
large ([`attachment-grid.md`](attachment-grid.md#the-mark-while-a-picture-is-not-on-the-server)),
the viewer says why beside its Delete, and the sync screen lists each note
holding a picture too large and opens it (`SyncModule.recordsHoldingTooLargeUploads`,
answered through `RecordHandler.recordsNamingAmong`, and `SyncModule.openRecord`,
which the composition root answers by pushing the note's editor).

## Fetching one back

Two things download: a drawing, through `open`, and the transfer pass,
through `fetch`. `open` reads local bytes first and downloads what this
device does not hold yet — usually because the pass has not got there, and on
the web because nothing else will.

Arriving bytes are **hashed against the address they came from before any key
is tried, and kept once they hash**, by `open` and by the pass alike. Bytes no
key here opens, or in a framing this build does not read, are still the
account's picture: they are held, never downloaded again, drawn from this
device as the reserved space or the glyph, and part of the full copy a backup
starts from. Keeping only what opens would download each of them again on
every launch. **Bytes that do not hash are the one refusal**: kept nowhere,
remembered in memory, and not asked for again by the pass in this process.
The ways `open` can fail are distinct on purpose: `BlobDeleted` (a device
deleted it), `BlobNotYetStored` (the account holds nothing there yet),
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
asks again for the wanted addresses whose wait is over, before anything from
its backlog: the first wait is five seconds, each "not yet" doubles it, and
it stops growing at five minutes. The set lives in memory, so a launch starts
every address over, and "Sync now" makes every one due at once. There is
nothing to wait on but time: an upload carries no sequence.

**The wanted set is one set, widened.** A backlog download that did not get
its bytes puts the address into it with the same schedule, so it is asked
again at step 2 when due and skipped by the backlog until then; the web build
only ever has what a drawing put there. One schedule for one question, rather
than a second set beside it. What each answer to `fetch` means:

```yaml
not yet:              wanted, the wait doubled; the pass goes on
deleted:              remembered, and left out of what is drawn; goes on
arrived, hashes:      kept, opened or not, and announced
                      (BlobStore.arrivals); goes on
arrived, not these bytes:
                      refused for this process, kept nowhere, and announced:
                      the drawing fetches again and meets the error itself;
                      goes on
a status, or a body that stalled:
                      wanted, the wait doubled, and the pass ends
no response, or no headers in time:
                      the pass ends, and nothing is wanted for it
```

**A failure ends the pass either way; what differs is whether the blob is put
off.** A server that answered, or began to, was reached, so the failure is
about that blob, and putting it off is what lets the next pass start on
another: a blob the server chokes on would otherwise stall every picture
behind it for good. A route that is gone has nothing to do with any blob, and
putting one off per pass would punish them in turn while the network is
simply down. `ApiException.timedOutIn` is what tells the two timeouts apart;
the status stays null for both, so everything else still reads a timeout as
unreachable
([`sync-scheduler.md`](sync-scheduler.md#a-dropped-route-hangs-for-over-two-minutes-unless-the-request-is-bounded)).

A tile hears its own address announced and loads again
([`attachment-grid.md`](attachment-grid.md#a-failed-image-load-is-never-retried-not-even-by-a-new-widget)),
and bytes it stores itself take the address out of the wanted set.

**"Deleted" is asked once per address per process.** The transport tells
`blob_deleted` apart from `blob_not_found` and `open` remembers the first in
`BlobStore`, so a redraw of the same picture is told again without a
download, and the notes read models leave the picture out from then on
([below](#a-drawn-attachment-list-is-not-the-notes-list)). A restart asks once
more; a table would need a rule for when a row may go, and a deleted address
never stops being one.

## The free lets go of what no note names

At the start of every pass, web included, `UnnamedBlobFree` forgets every
confirmed row no record names and removes its bytes. That is how a picture
another device removed leaves this device once its edit has been applied:
applying a version deletes nothing ([below](#deleting-is-an-act)), and the
free is not a delete either. **It sends nothing and queues nothing** — the
device whose act removed the picture already owes the server that — so a
wrong free costs one download and never a picture: everything it may take is
on the server. That covers a record this device cannot read, and the fork
path, where a picture only a queued branch names is freed in the moment
before the conflict copy names it and is downloaded again once it does.

```yaml
candidates:  confirmed rows only. A pending blob is the only copy there is,
             and "pending and named by nothing" is briefly true of every
             picture about to be named (the launch drop has those)
named:       a note row, trashed notes included, or a held version
             (addressesNamedAmong, the one answer every asker hears)
order:       rows forgotten in one transaction with the question; bytes
             removed once it has committed, one address at a time
```

**A store and a removal of one address never interleave.** A store writes
the bytes and then the row; the free forgets the row and then removes the
bytes. A drawing whose download lands between the free's commit and its byte
removal would otherwise end with a row naming nothing — which reads as held,
is never downloaded again, and never opens offline. So `BlobStore` holds a
lock per address in memory (it is one for the whole app), every store and
every byte removal takes it, and a removal under it removes bytes only when
no row names the address. Both halves are needed: the lock keeps a store from
falling between the check and the removal, and the check keeps a removal from
undoing a store that finished after the commit. The launch drop and the
delete pass remove bytes the same way. No lock is held across a transaction
or a request.

### The names a pass read are too old to free by

```yaml
trap:
  binds:
    - frontend/lib/sync/domain/unnamed_blob_free.dart
    - frontend/lib/sync/domain/attachment_transfers.dart
```

A pass reads what the notes name once, and it is tempting to free from that
read too: it is already in hand, and it is only a slice old. **The download
may use it and the free may not.** A stale read costs the download a slice at
worst — a picture named since is fetched by the next pass, or by its tile.
A stale read costs the free a picture: a write that named a confirmed blob
after the read — a conflict copy taking over a picture the pull just took off
its note, a held version arriving — would find its bytes gone. So the free
asks `addressesNamedAmong` again inside the transaction that forgets the
rows, and reads its candidates in there too, so a store waits for the commit
instead of landing between the read and the forget. Asking again can only
keep more, so the free and the download cannot chase each other.
`unnamed_blob_free_test.dart` names a picture just before the free's
transaction to show it.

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
every device shows as a broken tile. And last the pixel count, which is a
question only the dimensions can answer.

**There are two caps, because bytes are not pixels.** Under the byte cap
alone a two-megabyte PNG may declare twenty thousand by twenty thousand, and
the frame it asks for is 1.6 GB: a phone browser dies trying rather than
refusing, and a desktop reports a picture every native device measures from
its header as one that cannot be drawn. So `AttachableImage.maxPixels` caps
what a picture may cost as a frame — 2^26 pixels, one 256 MiB frame at four
bytes each — and a picture over it is refused as `tooLarge`, the answer that
tells the user to pick something smaller.

Google Keep refuses nothing by pixels: it takes the original and serves
downscaled copies, which its server can make because it reads the picture.
This server never reads one ([ADR-0001](../../../doc/adr/0001-server-never-reads-note-content.md))
and this client re-encodes nothing, so every device decodes the original —
and the weakest of them is what the number is set for. It clears everything
this app's own pickers produce (Android bounds a pick to 2560px), a 5K
screenshot and a 48-megapixel camera file.

### Measuring a picture, on each engine

```text
_measureFromHeader   ui.ImageDescriptor, the engine's own header reader.
                     Android, Linux, the VM — everything but a browser.
picture_size_web     an HTMLImageElement on a blob URL: the browser reads
                     the size out of the picture's own header, and an
                     element that is never in a document is never painted,
                     so no frame is decoded anywhere.
picture_size_native  one decoded frame. The fallback for an engine that has
                     no header reader, which is no engine this app ships on.
```

Every path that ships answers before a frame exists, so both caps are
applied to a picture nothing has decoded. The one path where a decode comes
first is the native fallback, which nothing reaches today; it is kept
because an engine that loses its reader would otherwise attach nothing at
all.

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

### `ImageDescriptor` has no width and no height on the web

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/attachable_image.dart
    - frontend/lib/notes/domain/picture_size_web.dart
    - frontend/lib/notes/domain/picture_size_native.dart
```

`ImageDescriptor.encoded` is the engine's header reader everywhere, and on
the web it is a stub: it returns a descriptor that holds the bytes and
answers `width` and `height` with `UnsupportedError`, so reading the header
there is not slower than decoding but impossible. The failure is quiet in
the worst way — `encoded` itself succeeds, so a `try` around the call catches
nothing, and the error escapes from the property access two lines below it
and arrives at the user as "we could not attach that picture".

Nothing on a development machine can see it: `flutter test` runs on the VM,
where the descriptor is real, so the suite stays green while the browser
refuses every picture.

**What decides is the `UnsupportedError`, not the platform.** `_measure`
tries the header read and falls back to `measurePictureSize` when the engine
answers that it has no reader — so `_measureFromHeader` lets that one error
through instead of turning it into a refusal, and every other failure still
becomes `ImageRefused` as before. Asking rather than testing `kIsWeb` costs
one `try` and means an engine that grows the reader gets the cheap path the
day it does, on whatever platform.

**The browser is asked with its own element, not with a decoder.**
`picture_size_web.dart` puts the bytes on a blob URL, hangs them on an
`HTMLImageElement` that never enters the document, and reads
`naturalWidth`/`naturalHeight` when `load` fires; `error` is the refusal.
The browser parses the header to answer that, and decodes a picture when it
paints one — so an element nothing paints costs no frame. **Nothing there
may call `decode()`**: that is a promise to paint, and it is the whole
allocation this path exists to avoid. The blob is made with the sniffed
type, because that is the `Content-Type` a blob URL serves and the element
reads.

A hand-written parser for the five sniffed formats was the other way, and it
is what the first paragraph of this page's describer rule rules out: a
picture is measured by the engine that will later draw it, so the
measurement doubles as proof the bytes decode. A parser answers from bytes
no decoder has agreed to, and the size it returns is a claim rather than a
fact.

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
the upload pass:  named by a note row or a held version
                  (addressesNamedAmong). Skipping a branch-only picture costs
                  a later upload once the copy names it; uploading one a
                  retry then discards would leave bytes on the account
                  nothing names
the free:         the same answer, over confirmed blobs only. A branch-only
                  picture that is confirmed may be freed before the copy
                  names it, and costs one download; one that is pending is
                  never a candidate
the launch drop:  named by a note row, a held version, OR a queued row's
                  payload (blobsIn, decoded per row). A queued row that
                  cannot be read keeps every blob, because dropping on a
                  guess deletes the only copy
```

Queued payloads stay out of the first two on purpose: decoding the outbox on
every pass to save one download on a rare gap buys nothing the pending set
does not already protect.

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
  a picture owes its delete; one that merely hears of it queues nothing and
  sends nothing, and its bytes leave this device by the free, which is not a
  delete either (above)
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
lets a first sync list every note before its pictures arrive. `BlobImage` is
the one door from a screen to `open`, keyed on the blob's address so
Flutter's own `ImageCache` decodes each picture once for every surface showing
it — which is also why a picture that arrives later has to evict that key
before anything draws it. The row rule, the states of a tile and the viewer
are [`attachment-grid.md`](attachment-grid.md).

## What is not here

A picture is the only thing a note can be given from a screen. A drawing
canvas and an audio recorder are each their own task, and so is redrawing a
picked photograph as a tile while its seal is still running — until that
lands, several pictures in a row appear one at a time with nothing else on
screen saying so. The whole body is buffered in both directions — 10 MiB of
Dart heap each way — which is the same cost the server accepts for `bytea`,
and streaming is a change to `ApiClient`'s shape rather than to this
pipeline's. A first sync downloads the whole account's pictures over whatever
network is up: downloading only on Wi-Fi is a task of its own, and so is a
per-device setting to keep only what is opened.
