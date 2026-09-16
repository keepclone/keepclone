---
id: ADR-0039
kind: decision
title: A note is a CRDT document of our own, and the core is its editor
area: client
status: accepted
built: none
decided: 2026-09-16
rationale:
  - id: r1
    kind: preference
    owner: user
    claim: >-
      AppFlowy is not needed. The document model is this project's, and
      the editor's backend may be written in Rust in the core if that
      helps build it.
  - id: r2
    kind: logical
    claim: >-
      Keep's range is small: paragraphs, two headings, bold, italic and
      underline, list items and check items with one level of indent, a
      title that is one line of plain text. An editor backend that owns
      every operation over that range is realistic, and the operations
      are enumerable.
  - id: r3
    kind: logical
    claim: >-
      A CRDT is not a layer over a document; it is the document. Deciding
      it while the model is designed costs a dependency. Deciding it
      later costs a second editor backend and a migration of shipped
      data, and nothing has shipped.
  - id: r4
    kind: logical
    claim: >-
      Stable block identity, the prerequisite for any merge that the
      2026-09-07 assessment found AppFlowy did not persist, is free in a
      model this project defines.
  - id: r5
    kind: empirical
    claim: >-
      Loro fits the model field for field: rich text with marks, a
      movable list whose concurrent moves converge, shallow snapshots for
      compaction, timestamps on operations, a wasm-first build. Its youth
      is the risk; yrs is the mature fallback and costs the reorder
      convergence and the timestamps.
    evidence: ../design-notes/2026-09-16-one-core-thin-shells.md
  - id: r6
    kind: logical
    claim: >-
      The editor backend reaches the document through one trait, so the
      model, the operations and the identities are fixed whichever crate
      implements them, and the crate can be swapped behind it.
  - id: r7
    kind: logical
    claim: >-
      The input layer is the one part no option shares. Contenteditable,
      composition and soft keyboards are where rich-text editors are
      hard, and that stays in each shell: ProseMirror as an input adapter
      on the web whose transactions map to core operations, a column of
      block widgets on Flutter.
  - id: r8
    kind: logical
    claim: >-
      A checklist is a block kind, not a view over paragraphs. ADR-0007
      made it a view because AppFlowy's node model and its selection
      service left no other seam; a model of our own has the seam.
  - id: r9
    kind: logical
    claim: >-
      Undo is the CRDT's local undo: it reverts this device's last
      operation and leaves what another device did in between, and it
      lives for the session, as Keep's does.
alternatives:
  - name: Keep AppFlowy's JSON canonical, with a strict schema both editors are checked against
    rejected_because: >-
      A Flutter package's serialisation as the format of a DOM editor,
      with no block identity in it and no merge semantics; a constraint
      kept for a package that is being removed.
  - name: Per-shell editors that convert at save, the core owning only the model
    rejected_because: >-
      Editing rules written twice, and two editors that drift in what
      they accept; the case for a Rust backend is that they cannot.
  - name: A snapshot document with fork detection and keep-both, as today
    rejected_because: >-
      It re-implements the conflict-copy machinery a merge makes rare,
      in a rewrite whose document model is being designed anyway.
  - name: A hand-rolled block-granular merge over a snapshot document
    rejected_because: >-
      Less code than it was in Dart but still a merge of our own with
      its own correctness risk, and it still forks on the same line; a
      crate is less code and merges the line.
  - name: yrs, the Rust Yjs
    rejected_because: >-
      Mature and the widest ecosystem, but a move is a delete and an
      insert that duplicates under concurrency, its operations carry no
      timestamps, and garbage collection has to be off to keep history.
      It is the fallback if the Loro spike fails, not the first choice.
  - name: Automerge
    rejected_because: larger states, slower, and weaker compaction, for the same merges.
  - name: super_editor or flutter_quill on Flutter
    rejected_because: >-
      Another package's document model to convert from; a column of
      block widgets over the core's model is how Keep's own Android
      editor is built.
supersedes:
  - ADR-0006
  - ADR-0007
depends_on:
  - ADR-0038
derives_from:
  - P001
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0039
binds:
  - frontend/lib/notes/domain/**
  - frontend/lib/notes/presentation/note_editor/**
  - frontend/doc/architecture/editor.md
  - frontend/doc/architecture/editor-screen.md
  - doc/architecture/records.md
detail:
  - doc/design-notes/2026-09-16-one-core-thin-shells.md
  - doc/design-notes/2026-09-07-crdt-assessment.md
---

# ADR-0039: A note is a CRDT document of our own, and the core is its editor

A note's content is one CRDT document in a model this project defines.
The core owns the model, every editing operation over it, local undo and
its serialisation; a shell renders it and turns input into operations.
AppFlowy goes, and with it the JSON it wrote.

## The model

```yaml
note:
  title:      plain text CRDT, one line; a pasted newline becomes a space, marks are refused
  meta:       registers, last-writer-wins by (hlc, device): pinned, archived, colour,
              rank (ADR-0015), trashed_at, created_at; updated_at is the max of both sides
  labels:     add-wins set of label ids (ADR-0017)
  attachments: add-wins set of blob references (ADR-0034's list, as a set)
  blocks:     movable list of block, each with a stable id
block:
  kind:       paragraph | heading1 | heading2 | list_item | check_item
  indent:     0 | 1                       # list_item and check_item only
  checked:    bool                        # check_item only
  text:       rich text with marks {bold, italic, underline}
```

That is Keep's range and nothing past it, the range
[ADR-0006](0006-appflowy-editor-stays.md)'s `F062` cut AppFlowy back to.
It is a block kind short of Keep in one place, quotes, which Keep does not
have either.

## Why the core is the editor

The maintainer does not need AppFlowy, and the range above is small
enough that a backend owning every operation is a bounded piece of work:
insert and delete text, split and merge blocks, toggle a mark, change a
kind, indent, tick, move. The rule the Dart tree worked hardest for, that
a backspace undoes the automatic list marker a soft keyboard just made,
is one operation in the core rather than an interceptor in a package.

With one backend there is one editing logic. A shell contributes the
input layer only: on the web, ProseMirror handles contenteditable,
composition and the caret, and every transaction is mapped to core
operations, with the core's state rendered back into it. The schema is
small enough that the mapping is too. On Flutter, a column of block
widgets over the model, a text field per block, which is how Keep's own
Android editor is built. This constrains the product: a shell cannot have
an editing behaviour the core cannot express. For Keep's range that
constraint is cheap.

## Why a CRDT, and why now

The [2026-09-07 assessment](../design-notes/2026-09-07-crdt-assessment.md)
said no under the scope it had, and named its costs: no stable block ids,
Rust per platform, weeks binding an editor to a CRDT document, and the
retention tension. The rewrite removes the first three. The model above
carries ids from day one; Rust per platform is now the architecture; and
with the editor backend in the core, the CRDT's operations are the
editor's operations, so there is nothing to bind. The fourth is answered
in [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md).

What it undercounted is the everyday case for one person: the same note
open in a laptop tab and on a phone. Today that holds the phone's editor
until it closes ([ADR-0030](0030-versions-arriving-under-a-live-editor.md)).
With the document a CRDT, the laptop's edit lands in the open editor, as
in Keep. Pinning on one device while typing on the other stops being a
conflict copy. Two devices typing in the same line converge.

Now rather than later because a CRDT is the document. Its operations are
what the editor backend speaks, its identities are what the shell renders
by, its encoding is what crosses the wire. Retrofitting it would rewrite
the backend and migrate shipped data. There is no shipped data.

## The crate

Loro, pinned. Its rich text carries marks, its movable list converges on
concurrent moves, which is what a checklist drag needs, it records
timestamps on operations, which a history view needs, and it compacts by
shallow snapshot, which ADR-0040 relies on. It is young and one company
maintains it. The editor backend talks to a trait, so if the spike finds
it wanting, yrs replaces it behind the trait at the cost of reorder
convergence and timestamps.

## What this changes about checklists

[ADR-0007](0007-checklists-are-a-view.md) made a checklist a view over
paragraphs because AppFlowy left no other seam, and it forced the view
order to be the document order. A check item is now a block kind, its
order is the block list's order, and the sink of a ticked item is a move.
The four attributes it kept inside `data` become fields. Nothing the user
sees changes.

## Cost accepted

A dependency in the middle of the product, with a format that is the
crate's binary encoding wrapped in this project's envelope and versioned
by [ADR-0026](0026-payload-format-versioning.md)'s rungs. A document
carries its deleted text until compaction. Two models on the web, the
core's and ProseMirror's, kept in step by a mapping.

## To change

Swapping the crate is the trait's job and a format rung. Widening the
range is an operation and a block kind in the core, then rendering in
each shell. Giving the document back to a package is this decision over
again.

## Relations

Depends on [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md),
without whose core there is nowhere for one editor backend to live.
Supersedes [ADR-0006](0006-appflowy-editor-stays.md) and
[ADR-0007](0007-checklists-are-a-view.md) as said above; both keep their
reasoning, which was right about the package they were written for.
