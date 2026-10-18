# document — a note, its editor, an account record, and their bytes

```text
src/model.rs         the note as plain values: Note and its typed fields,
                     FieldWrite, CopyOrigin, CopyCause, BrokenNote, Line,
                     Heading, Key, LineAttribute, Mark, RichText, Order
                     (keys, placements, the one-level view), Checklist
                     (the view), Anchor, AttachmentRef; Note and every
                     type it holds derive serde, for the sync crate's
                     index of what each note says
src/rank.rs          ADR-0015's rank_between, ported from the Dart client;
                     Rank, a note's rank, and Rank::before_all, a rank
                     above every other
src/document.rs      trait Document: reads, one read per field and the
                     field write, primitive writes on the body,
                     a key minted from a newline, commit, undo groups,
                     anchors, the sync surface, and the reads a sync
                     layer takes of a note (attachment hashes, trash
                     stamp, rank); trait SyncSurface, which every
                     Document is and a map record is too;
                     DocumentError, ImportOutcome
src/copy.rs          what a fork's copy carries: mark_as_copy, and
                     rewrite_attachments under addresses its caller
                     gives, with exactly the commits the copy's history
                     is made of
src/editor.rs        the editing rules over &mut D, one commit each;
  editor/text.rs       characters, marks, the bullet, the title,
                       registers, the sets
  editor/lines.rs      return, markers continued and renumbered,
                       backspace at a line's start, forward delete,
                       headings
  editor/checklist.rs  checkboxes, the tick, indent, the drag, the cross,
                       a nested row as one item
  editor/ranks.rs      placements: ranks where lines are placed, ties
                       apart
src/marker.rs        markers after leading spaces, their arithmetic
src/session.rs       Session<D>: the pending toggle, the armed automatic
                     edit, the typing step over an injected Clock,
                     anchors; what a shell drives
src/loro/            LoroDocument, the one implementation, and body.rs,
                     how a line's attributes sit on its \n; MapRecord,
                     an account record as a map of scalars, with the
                     timestamp the caller passes; the only module that
                     names `loro`
tests/               operations, checklist, rank, session, undo,
                     convergence, sync_surface, document, map_record,
                     copy;
                     support/ builds
                     notes and pairs of devices
examples/state_size  ADR-0039's size gate, printed as a table
```

## The rule that makes it a slice

**It knows what a note is, and what a map record is, and nothing about
where either goes.** No wire, no envelope, no padding, no record id, no
storage: the crate hands out bytes and takes bytes, and ADR-0040's sync
is the caller's, through `SyncSurface`. What a settings entry means is
not here either; a map holds scalars under keys. No plaintext index
either; `Note::plaintext()` is all a search gets.

## Where the cut runs inside it

**The editing rules are written once, over the trait.** `editor` and
`session` never name the CRDT, so a second implementation behind
`Document` is a sibling of `src/loro/` and not a second editor
(ADR-0039 r6). The Cargo manifest is the only other place `loro` is
named. `cairn arch check` does not open `.rs` files, so this registry
cannot hold that line; `grep -rlE '(^|[^:[:alnum:]_])loro::'` over the
crate's `src/`, outside `src/loro/`, returning nothing is what does.

## What reaches it

No shell yet. `may_depend_on` is empty because the crate depends on no
other slice. The facade (`application`) reaches the note through
`LoroDocument` and `Session`, and the account records through `MapRecord`
and the `Settings`, `Labels` and `Devices` views. The `sync` slice reaches
`SyncSurface` over `MapRecord` and `LoroDocument`, the views a pass
acts on, a note's attachment hashes, trash stamp and rank, and the copy
functions a fork writes with; the
`playground` slice reaches the note, as a developer tool for reviewing
it.

The specification of the document and every operation is
[`../../architecture/document.md`](../../architecture/document.md).
