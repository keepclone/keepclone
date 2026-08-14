# Records

The vocabulary every other page here uses: what a record is, what a payload
carries, and what a note is made of. Nothing on this page is about *moving*
one — that is [`wire-contract.md`](wire-contract.md).

## One note, one snapshot

A note syncs as a single snapshot carrying both its metadata (title,
pinned, archived, labels, rank, `trashed_at`) and its document content
([ADR-0011](../adr/0011-one-snapshot-per-note.md)).

The client still separates Note from Document as a UI and state boundary —
the notes list reads note state without touching document blobs, and
`EditorSession` owns the document. **That split is local and does not exist
on the wire.** Anyone tempted to "fix" the inconsistency should read
ADR-0011 first; it is deliberate.

Snapshots, not editor operations: an operation only means something against
the exact document state that produced it, and reconciling two devices'
operations is OT or a CRDT — deferred
([ADR-0002](../adr/0002-notes-sync-as-whole-snapshots.md)). AppFlowy
transactions stay local, driving undo/redo and telling the repository *when*
to queue.

## Everything is a record

A note is a record. The account's labels are a record. Its settings are a
record, and so are its device names. The server has **one** concept — an
opaque id and an opaque blob — and the *kind lives inside the encrypted
payload*, so it cannot tell them apart
([ADR-0018](../adr/0018-records-on-the-wire.md)).

Opaque, but not shapeless: a record id is a lowercase v4 UUID, so that no id
stands out from the rest. The client rejects anything else where records
enter the sync queue, in every build mode, and the server rejects a
non-conforming id on push — reads and purges stay permissive, so nothing
already stored can become unreachable. It is a tripwire against our own bugs
rather than a defence against a hostile client;
[`doc/security.md`](../security.md) says why.

Inside the ciphertext, every payload carries a small envelope beside its
content: `kind` (which domain owns it), `format` with `min_read`/`min_write`
(which payload generation wrote it and how an older reader may treat it,
[ADR-0026](../adr/0026-payload-format-versioning.md)), and `parent_change_id`
(the version this edit was based on,
[ADR-0027](../adr/0027-fork-detection-and-resolution.md)). The server sees
none of these fields, deliberately. What a reader does with the format pair is
[`versioning.md`](versioning.md); what `parent_change_id` is compared against
is [`sync-loop.md`](sync-loop.md).

The client is not so abstract: it keeps real `notes`, `documents`, `labels`,
`note_labels` and `settings` tables, with a note's labels as an ordinary
relation. The record view exists only at the wire boundary, which is the only
place that must not understand anything — a note's labels are an array inside
its payload there, and nowhere else.

## Kinds

Every payload names its own kind — `note`, `labels`, `settings`, `devices` —
and that is the only thing that says what a record is. A payload with no kind,
or one this build does not recognise, is **held** rather than guessed at, so a
record type added later waits on an older client instead of being applied as
the wrong thing.

Held, not skipped, because the cursor is forward-only: a record passed over is
a record lost, and the upgrade that would understand it never sees it again
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)). The kind also
selects the feature that owns the record — in both directions, through one
gateway — rather than a branch in the sync layer
([ADR-0023](../adr/0023-records-route-to-their-domain.md)). Both are built.

The three kinds that are not notes have their own page:
[`account-records.md`](account-records.md).

## Ordering

**Order** is a lexicographic rank string in the note's metadata, so the
server never learns it, and inserting between two notes rewrites one note
rather than the tail — which matters because every reorder rewrites a whole
snapshot ([ADR-0015](../adr/0015-ordering-via-rank-strings.md)). Bootstrap
pulls the latest snapshot per note by `seq` as a best-effort order and sorts
locally once decrypted.
