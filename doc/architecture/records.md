# Records

The vocabulary every other page here uses: what a record is, what a payload
carries, and what a note is made of. Nothing on this page is about *moving*
one — that is [`wire-contract.md`](wire-contract.md).

## One note, one record

A note syncs as a single record whose document carries both its metadata (title,
pinned, archived, labels, `colour`, rank, `trashed_at`, `created_at`, whether
its checkboxes show, and — for a note a device kept as a copy of another —
`forked_from` and `copy_cause`) and its document content ([ADR-0011](../adr/0011-one-snapshot-per-note.md)).

The client still separates Note from Document as a UI and state boundary —
the notes list reads note state without touching document blobs, and
`EditorSession` owns the document. **That split is local and does not exist
on the wire.** Anyone tempted to "fix" the inconsistency should read
ADR-0011 first; it is deliberate.

A note's rows are its CRDT document's changes, never the editor's
operations: the core's document is what merges
([ADR-0039](../adr/0039-a-note-is-a-crdt-document-of-our-own.md),
[ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).
The Dart client under `frontend/lib/` writes whole snapshots, and its
AppFlowy transactions stay local, driving undo/redo and telling its
repository *when* to queue; it does not sync against this wire until the
Flutter shell is re-plumbed onto the core (`F100`).

## Everything is a record

A note is a record. The account's labels are a record. Its settings are a
record, and so are its device names. Each is a CRDT document synced as
deltas and checkpoints
([ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).
The server has **one** concept — an opaque id and opaque rows, each a
`checkpoint` or a `delta` — and *what a record is lives inside the
encrypted payload*, so it cannot tell them apart: every type writes both
kinds of row ([ADR-0018](../adr/0018-records-on-the-wire.md)).

Opaque, but not shapeless: a record id is a lowercase v4 UUID, so that no id
stands out from the rest. The client rejects anything else where records
enter the sync queue, in every build mode, and the server rejects a
non-conforming id on push — reads and purges stay permissive, so nothing
already stored can become unreachable. It is a tripwire against our own bugs
rather than a defence against a hostile client;
[`doc/security.md`](../security.md) says why.

Inside the ciphertext, every row carries a small header in front of the
document's bytes: `type` (what the record is), and `format` with
`min_read`/`min_write` (which payload generation wrote it and how an older
reader may treat it, [ADR-0026](../adr/0026-payload-format-versioning.md)).
No parent is named: a CRDT document's own version says what an edit builds
on. The server sees none of these fields, deliberately, and the padding
around them keeps their size from saying anything either
([ADR-0041](../adr/0041-note-payloads-are-padded.md)). What a reader does
with the format pair is [`versioning.md`](versioning.md); the frame itself
is [`doc/encryption.md`](../encryption.md#the-sealed-body).

The client is not so abstract: it keeps real `notes`, `documents`, `labels`,
`note_labels` and `settings` tables, with a note's labels as an ordinary
relation. The record view exists only at the wire boundary, which is the only
place that must not understand anything — a note's labels are an array inside
its payload there, and nowhere else.

## Types

Every payload names its own type — `note`, `labels`, `settings`, `devices`
— and that is the only thing that says what a record is. A payload with no
type, or one this build does not recognise, is **held** rather than guessed
at, so a record type added later waits on an older client instead of being
applied as the wrong thing. The core's engine knows all four: `note` is the
note document, the other three are maps.

Held, not skipped, because the cursor is forward-only: a record passed over is
a record lost, and the upgrade that would understand it never sees it again
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)). The kind also
selects the feature that owns the record — in both directions, through one
gateway — rather than a branch in the sync layer
([ADR-0023](../adr/0023-records-route-to-their-domain.md)). Both are built.

The three types that are not notes have their own page:
[`account-records.md`](account-records.md).

## Colour

**A note's colour is one hex string, `#RRGGBB`, and it is always the light
value** ([ADR-0033](../adr/0033-note-colour-is-a-hex-rendered-per-brightness.md)).
Absent means Default. It is a value rather than a name from a closed set, so
an importer translates whatever palette it came from into the field instead
of agreeing a vocabulary with this app first; each client then renders its
own brightness from the one stored value, which is what keeps the same note
the same colour across devices that are not in the same theme.

**A reader that meets anything else shows the note uncoloured**, throws
nothing, quarantines nothing, and hands the value back exactly as it
arrived. Colour is decoration: holding a record over it would cost the user
their text, and normalising it would strip it for every device that does
understand it. It is a declared payload field, so the round-trip is the
client's own column rather than ADR-0026 §3's carry-through of unknown
fields. The field is additive and coupled to nothing, so it did not bump the
payload generation.

## Attachments

**A note names the blobs it holds in an `attachments` list on its own
record**, beside `title` and `document`, rather than as nodes inside the
document ([ADR-0034](../adr/0034-attachments-are-a-list-on-the-note-record.md)).
Each entry carries the content address of an encrypted blob and enough to
draw a placeholder for it before the bytes arrive. Like every other field
on the record it is sealed inside the payload, so the dimensions are as
private as the title; they sit on the note rather than inside the blob
because a card's height is predicted before any blob is fetched
([ADR-0031](../adr/0031-a-card-from-the-core-a-layout-per-shell.md)). The blobs themselves are
stored and addressed separately
([ADR-0014](../adr/0014-attachments-as-content-addressed-blobs.md)); this
field is only the reference.

It is a field rather than a node because Keep draws attachments as a grid
above the title and never in the text flow, because it leaves AppFlowy's
model alone, and because deleting a picture compares a note's list before and
after the write that took it off — one field access, against a tree walk.

**A note holding an attachment and nothing else is not empty.** "Content"
stops meaning "a title or text in the body" the day this field exists,
which reaches the discard of a new note, what a card draws, and how a
preview is derived.

**An entry is refused, not dropped.** It carries a `hash` that is 64
lowercase hex, a non-empty `mime`, and — for an `image/*` entry — a `width`
and a `height` as whole pixels; a `width` and `height` are optional for an
entry of any other kind, because only something drawn to a size needs its
space reserved before the bytes arrive. An entry failing any of that holds
the record ([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md))
rather than being skipped: a dropped entry is a reference that vanished. The
next edit on that device pushes the note without it, every device loses the
picture, and its blob is left counting against the account with nothing that
will ever delete it, because deleting is an act and nothing finds an orphan
([ADR-0014](../adr/0014-attachments-as-content-addressed-blobs.md) §5) — so
the record is held, which is reversible, instead of a picture being lost,
which is not.

**Built** as of `F078`: the field, its refusals, the local relation under it
and the outbox hold that keeps a note from going out while the account
cannot fetch what it names. Nothing on a screen puts an entry on a note yet,
and nothing draws one.

## Ordering

**Order** is a lexicographic rank string in the note's metadata, so the
server never learns it, and inserting between two notes rewrites one note
rather than the tail — a reorder is one register written in one note's
document ([ADR-0015](../adr/0015-ordering-via-rank-strings.md)). Bootstrap
reads each note's newest checkpoint and the deltas after it by `seq`, as a
best-effort order, and sorts locally once decrypted.

**`rank` is required, and generation 1 means a note payload that carries
one.** Every note has a rank from the moment it is created, so a payload
without one is not an older note — it is a malformed record, and it is held
like any other record this build cannot read
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)). Nothing
substitutes a value for it: a note handed a rank nobody chose lands
somewhere nobody put it, on this device and on every device it is pushed
back to. That is the opposite reading to `colour`, which degrades, and the
difference is what the two fields are for — decoration can be missing, a
position cannot.

Requiring it bumped no payload generation, and [ADR-0026](../adr/0026-payload-format-versioning.md)
is why: there is no production data, so there is no absent-field generation
to grandfather, and a generation-1 decoder that filled the field in would be
the compatibility rung this deliberately does not have.

**Two notes may share a rank**, and readers order by `(rank, id)` because of
it. Minting is deterministic — every locally created note, conflict copies
included, takes `rankBetween(null, lowest)` — so two devices that were
offline when they made their first note compute the same string. The id is
what makes the resulting order identical everywhere rather than left to the
local database.
