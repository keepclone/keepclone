---
id: ADR-0011
kind: decision
title: One snapshot per note — no note/document split on the wire
area: system
status: superseded
built: full
decided: 2026-08-01
revised: [2026-09-16]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The split existed because the two halves were expected to sync
      differently — note-domain events beside document operations, for
      OT. Once documents became snapshots the note-domain change log was
      the last piece of an abandoned model: write-only, never read, never
      returned by pull.
  - id: r2
    kind: empirical
    claim: >-
      Bandwidth is not the argument. A metadata write re-uploads ~1.5 KB
      for a typical note and ~43 KB for one at Keep's ~20k character
      limit, which at a few dozen metadata actions a day is noise.
  - id: r3
    kind: logical
    claim: >-
      The real cost — a metadata write carrying a possibly-stale body —
      is narrowed by clients draining pull before they push and made
      recoverable by retained history.
  - id: r4
    kind: logical
    claim: >-
      The split would have cost a stream discriminator the server has to
      see in order to group by it: a column that exists only to serve a
      distinction the server is not supposed to have.
alternatives:
  - name: Two snapshot streams per note, metadata and document
    rejected_because: >-
      It needs a discriminator column the server would have to read, a
      second convergence domain, and a client that merges two streams per
      note — for a bandwidth saving that is noise at this size.
refines: [ADR-0002]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0011
binds:
  - frontend/lib/notes/domain/note_snapshot.dart
  - frontend/lib/sync/**
  - doc/architecture/records.md
detail:
  - doc/architecture.md
---

# ADR-0011: One snapshot per note — no note/document split on the wire

A note syncs as **one snapshot** carrying both its metadata (title, pinned,
archived, labels, rank, `trashed_at`) and its document content. The server
stores one kind of row and knows of no domains.

The client keeps the Note/Document split as a UI and state boundary — the
notes list reads note state without touching document blobs, and
`EditorSession` owns the document. **The split is local; it does not exist
on the wire.**

## Why

The original split existed because the two halves were expected to sync
differently: note-domain *events* (`pinned`, `titleChanged`) alongside
document *operations*, with the server relaying both for OT. Once documents
became snapshots ([ADR-0002](0002-notes-sync-as-whole-snapshots.md)), the
note-domain change log was the last piece of an abandoned model. It was
write-only — stored, never read, never returned by `pull` — and its
`change_type` discriminator leaked a per-note behavioural timeline for no
benefit.

Two things settled it in favour of one entity rather than two snapshot
streams:

- **Bandwidth is not the argument.** A metadata write under one entity
  re-uploads the whole note: ~1.5 KB for a typical note, ~43 KB for one at
  Keep's ~20k character limit. At a few dozen metadata actions a day that is
  noise. Attachments would have changed this, which is exactly why they are
  not inlined ([ADR-0014](0014-attachments-as-content-addressed-blobs.md)).
- **Retained history makes the loss recoverable.** The real cost of one
  entity is that a metadata write carries a possibly-stale body, so pinning
  from a device that has not caught up can revert someone's typing. Two
  mitigations make that acceptable: clients drain `pull` before they push,
  which narrows the window to true simultaneity, and full history
  ([ADR-0016](0016-snapshot-cadence-and-retention.md)) means the overwritten
  version is still there to restore.

Against that, the split cost a stream discriminator that the server would
have to see in order to group by it — a column that exists only to serve a
distinction the server is not supposed to have.

## Cost accepted

- A metadata-only action creates a version whose body is identical to the
  previous one. A history browser should dedupe client-side after
  decryption.
- Metadata-first bootstrap (sync the list fast, fetch bodies lazily) is
  foreclosed. At personal-notes scale this is not decisive.
- Reordering a note rewrites its whole snapshot. Rank-based ordering
  ([ADR-0015](0015-ordering-via-rank-strings.md)) is what keeps a drag to a
  single note rather than renumbering the tail.

## What it does not cover

A note's labels ride inside its snapshot, but a *label itself* is
account-scoped. Rather than widen what a snapshot means, the wire was
generalised from notes to **records**
([ADR-0018](0018-records-on-the-wire.md)): a note is one kind of record, a
label set is another. This decision is unchanged by that — a note is still
exactly one snapshot — it simply is no longer the only thing that syncs.

## To change

Splitting again means a discriminator column, a second convergence domain,
and a client that merges two streams per note. Do not reach for it unless
attachments end up inlined after all, or per-field conflict resolution
becomes a real requirement.

## Revisions

- **2026-09-16** — Superseded by
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md). A
  note is still one record and there is still no discriminator the server
  groups by, but its rows are deltas and checkpoints rather than each a
  whole snapshot. r1 and r4 survive inside that record; r2's bandwidth
  figure no longer describes the wire.

- **2026-08-01** — Unchanged in substance; `note_id` became `record_id` when
  the wire generalised to records ([ADR-0018](0018-records-on-the-wire.md)).
  "One snapshot per note" now reads as "one snapshot per record", and notes
  reference labels by id rather than by name.
