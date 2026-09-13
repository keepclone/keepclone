# Attachments on the client

What turns bytes into something a note can point at: sealing them, keeping
them on the device, getting them to the server, and fetching one back when
something is about to draw it. Nothing here knows what a note is — an
attachment goes in as bytes and comes back as an address.

The decisions are
[ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
(content-addressed blobs, lazy fetching, the pin) and
[ADR-0034](../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md)
(where a note points at one). The framing is specified in
[`doc/encryption.md`](../../../doc/encryption.md), because another client has
to reproduce it byte for byte.

## Three seams, in `sync/`

```text
BlobEnvelope   plaintext ⇄ the uploaded byte string. Knows the keyring and
               the framing; knows nothing about storage or the network.
BlobStore      the bytes and the row about them. Knows the `blobs` table and
               the BlobBytes port; knows nothing about crypto or the wire.
BlobService    attach, open, copyHeld, uploadPending. The only thing
               holding all three, and the only one the rest of the app
               calls.
BlobCollector  the sweep: what the account stores minus what its records
               name, and the reverse. Knows the transport, the store and
               the record gateway; knows nothing about crypto, and never
               asks for a byte.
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

**Nothing evicts a blob.** Every fetched one stays. The account's reference
set caps how many there can be, so the cache cannot exceed what the account
holds, and a budget can be added later without changing anything here. What
that makes trivially true today is that a blob this device attached is never
evicted; the retention rule the pin implies becomes load-bearing the day
eviction exists.

## Delivery, and what a failure does

`uploadPending` runs inside the flush, between the pull and the push, so a
note's bytes are on the server in the same pass that would carry the note
rather than a tick later. The scheduler's in-flight guard is what stops two
passes overlapping. A blob stays in the pending set until the server confirms
it — until that moment this device holds the only copy.

```yaml
unreachable / 5xx / timeout: >-
  The row stays pending and the pass stops: nothing else in the set will get
  through either. Being offline is an expected state here, not an error to
  surface.
hash_mismatch: >-
  This build sealed or hashed wrongly. Logged severe, row left pending and
  the pass goes on: a fixed build heals it, where dropping the row would
  lose the only copy.
blob_too_large: >-
  A deployment whose ceiling is below what `attach` refuses against. Handled
  the same way, and for the same reason.
a refused session: >-
  Not about a blob at all. It ends the flush, having already been reported
  to whoever owns the session by `ApiClient`.
```

A blob put **back** into the pending set is uploaded again rather than
treated as lost. That is what a device does when it learns the account no
longer holds a blob it attached, which is how ADR-0014's residual race costs
a round trip instead of an image.

## Fetching one back

`open` reads local bytes first and downloads only what something is about to
draw, which is what lets a device hold the account's whole reference set
while caching almost none of the bytes.

Arriving bytes are **hashed against the address they came from before any key
is tried**, and nothing is kept until they have both hashed and opened. The
three ways it can fail are distinct on purpose: `BlobUnavailable` (the
account no longer holds it), `BlobAddressMismatch` (these are not the bytes
that address names) and `DecryptionFailure` (no key on this device opens
them, which a keyring arriving later would fix).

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
one off — references only, never bytes: a detach leaves the blob exactly
where it is, because reclaiming a blob is the sweep's, once no note in the
account names it. The shape of an entry and what makes one refusable are
[`records.md`](../../../doc/architecture/records.md#attachments).

**A note does not go out ahead of its bytes.** The outbox gate holds a
record naming a blob in the pending set under `blobs-not-yet-stored`, asking
the record's own domain which hashes it names rather than reading the field
itself ([`outbox-gate.md`](outbox-gate.md)). Because `uploadPending` runs
between the pull and the push, an online pass delivers the bytes and
releases the row in the same flush; what leaves the hold standing is being
offline.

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

## The sweep

`BlobCollector` gets the account's storage back. It runs inside the flush,
after `uploadPending` and before the push, and does two subtractions over
one pair of sets:

```text
stored set     the transport drains the account's listing -- (hash, size),
               keyset-paged, and no blob bytes at all
reference set  RecordGateway.referencedBlobs, the union over every domain
               that names a hash. Only notes do, and there it is a
               `select distinct` over `note_attachments`
propose        stored - referenced  ->  POST /attachment/blobs:collect
heal           referenced - stored, narrowed to what this device holds
               bytes for  ->  BlobStore.returnToPending
```

**The reference set is asked of the domains, never read off a table.** Two
defaulted hooks on `RecordHandler` — `referencedBlobs` and
`holdsUnappliedVersion` — with a fan-out on `RecordGateway`, the same
inversion `blobsIn` and `isFrozen` already use: sync must not import
`notes/`, and a gate that read `attachments` itself would make one kind's
field something sync understands generically (ADR-0023).

A caught-up device's reference set is the **account's**, not merely its own:
every device pulls every record and each record carries its own list, so the
subtraction is sound having downloaded nothing.

### Five rails, and only three of them are here

Rails 3 and 4 are the server's and shipped with the store. What the client
owns is the abstentions:

```yaml
1 the pull drained:        a device that is behind has an incomplete
                          reference set. The engine hands the sweep the
                          `drained` flag from its own pull.
2 nothing is set aside:    the quarantine ledger is empty and no domain
                          holds an unapplied version. Such a version's
                          hashes live in a payload, invisible to the
                          reference set (ADR-0024, ADR-0030). A *trashed*
                          note is fine -- it still carries its list.
5 the outbox is empty:     a queued row is a payload frozen at flush time,
                          so it can name a hash the domain tables no longer
                          name. `pendingChangeCount`, every row, held or
                          not.
```

**They gate the proposal and nothing else.** The heal runs under every one
of them, because putting a blob back can only ever add one and the device
most likely to be missing one is the device in an odd state. A blob a record
names and neither side holds is reported and left alone — pinning it would
leave a pending upload that never drains.

`observedSeq` is the position the pull left the cursor at, and satisfying
rail 3 costs nothing because of it: `pull` skips to the account's high-water
mark on any page below the page size, and that mark is `accounts.last_seq` —
the very column `:collect` compares against. Which is why the sweep goes
*before* the push: a push allocates sequences and would leave the observed
position stale against an account this device itself moved.

### The cadence, and what it writes down

Once per app run, on the first flush whose preconditions hold, and then at
most daily — never on the five-second tick, because the listing is the one
part of this that grows with the account and an orphan costs storage and
nothing else.

A listing that fails ends the sweep having written nothing, the cadence
included, so the next flush tries again: being offline is an expected state.
Anything past a listing that worked counts as a sweep, **including an
abstention** — otherwise a device that can never satisfy rail 5 would list
the account every five seconds.

Two key/value rows carry the result: when this device last swept, and what
that sweep freed. They gate nothing — the cadence runs off an instant the
collector holds in memory — and exist so the sync screen can say what
happened before the process was restarted. The figure is taken from the
sizes the *listing* named, not from this device's own `blobs` rows: an
orphan is usually a blob this device never held.

A sweep that freed nothing and a sweep the rails stopped are one state from
outside, and the sentence on screen says "nothing was freed" rather than
"there was nothing to free" for exactly that reason. Which precondition
failed is a log line.

`SyncModule.reclaimNow` is the control on the sync screen. It arms the
collector and asks for a flush rather than sweeping directly, because the
two facts a sweep cannot answer for itself are facts of a flush — so the
press gets a sweep that can actually propose something.

## What draws one

A note's pictures are a collage above its title, on the card and in the
editor alike, laid out from the dimensions on the record and never from a
byte — so a card reserves its space before anything is fetched, which is what
this pipeline's laziness is for. `BlobImage` is the one door from a screen to
`open`, keyed on the blob's address so Flutter's own `ImageCache` decodes each
picture once for every surface showing it. The row rule, the four states of a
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
