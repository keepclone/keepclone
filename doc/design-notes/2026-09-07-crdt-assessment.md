# A CRDT under a blind snapshot wire, and why not yet

- **Area**: system
- **Date**: 2026-09-07
- **Occasion**: asked directly whether keepclone uses a CRDT, and whether one
  would beat what it does today

## The question

Would a CRDT be better than what this project does for concurrent edits, what
would it cost, and what would it look like?

The question arrived phrased as "better than last-write-wins and note
locking", and the first job was to say that neither is what is there. Notes
have not been last-write-wins since 2026-08-09
([ADR-0027](../adr/0027-fork-detection-and-resolution.md) retired that half of
[ADR-0002](../adr/0002-notes-sync-as-whole-snapshots.md)'s accepted cost), and
nothing in this system has ever locked a note. That misreading is worth
recording, because it is the one a reader arrives with: an offline-first notes
app that does not merge is *assumed* to be losing writes.

## What is actually there

```yaml
mechanism: fork detection, then keep both      # ADR-0027, ADR-0028, ADR-0030
causality: parent_change_id, inside the ciphertext
gate:      the outbox checks before a push; the server enforces it with a
           compare-and-swap on expected_seq_by_record_id   # B022
outcome:   the pulled version stays the note; the local edit becomes a
           new record carrying forked_from and copy_cause
lww:       settings only — a lost race costs one re-selection from a menu
locking:   none. Every `lock` in the tree is a Postgres advisory lock for
           seq allocation, the keyring lock, or the drag's axis lock.
```

So a CRDT is not competing with last-write-wins here. It is competing with
keep-both, and keep-both already loses nothing (ADR-0027 r5). **What a CRDT
would buy is convenience, not safety** — and that reframing is most of the
answer.

## What it would buy, precisely

Three things, and they are real:

- Two devices editing one note concurrently merge instead of producing a copy
  the user has to reconcile by hand.
- A remote version could land in an open editor. Today
  [ADR-0030](../adr/0030-versions-arriving-under-a-live-editor.md) freezes the
  note in both directions while a session holds an unassembled edit, which is
  the right answer without a merge and an unnecessary one with it.
- Metadata conflicts disappear entirely. Pinning on the phone while typing on
  the laptop is a fork today, because
  [ADR-0011](../adr/0011-one-snapshot-per-note.md) puts every field in one
  blob and the whole blob is the unit of conflict. Per-field registers would
  not conflict at all.

The third is the one that is easy to miss, and it is the most frequent of the
three in ordinary use.

## What the scope says about the first one

The gain scales with concurrency, and concurrency is bounded here by
decisions that are not up for revision in this note:

- [`../prototype.md`](../prototype.md), under "Explicitly out of scope":
  "Voice memos, drawings/canvas, reminders, **collaborative editing**. […]
  this is built for one person's notes, synced across their own devices."
- [`../architecture/scope-and-limits.md`](../architecture/scope-and-limits.md):
  "Multi-user collaboration and a hosted multi-tenant mode" — not built, not
  planned.
- `F032` ("Sharing with per-note key wraps", v5) is invite-based sharing over
  `wrapped_keys`. It is not simultaneous editing, and nothing in
  [`../encryption.md`](../encryption.md)'s sharing design implies it.

ADR-0002 r3 did this arithmetic once already: "for one user's devices it buys
little over last-write-wins". That claim has aged well, and it aged into a
stronger form — it now buys little over keep-both, which is strictly better
than last-write-wins was.

## The blocker anyone must know first

**An AppFlowy node has no stable id that survives storage or sync.**

`appflowy_editor 6.2.0`, `node.dart:241-257`: `Node.toJson()` writes `type`,
`children` and `data`, and nothing else. `Node.fromJson` never reads an id and
falls through to `id ?? nanoid(6)` (`node.dart:43`). Every `Document.fromJson`
therefore mints an entirely fresh set of node ids, and the persisted
`content_json` carries none. The code already knows this:
`frontend/lib/notes/domain/checklist_order.dart:371-373` locates a line with
`identical()` inside one in-memory tree, because there is nothing durable to
compare.

This constrains **every** merge idea, not only a CRDT — a three-way merge over
blocks needs the same identity. It is not a wall: the way through is the one
[ADR-0007](../adr/0007-checklists-are-a-view.md) already took for `checked`,
`indent` and `order` — an attribute inside `data`, which "round-trips through
`content_json` like the text does". A `block_id` would go the same way, plus a
normalisation pass that stamps ids on nodes the editor creates (Enter, paste,
split) before anything is persisted.

That is a week of work standing in front of any merge work at all, and it is
the fact this note most wants to leave behind.

## The design, if it is ever built

### A CRDT does not need a fork-tolerant wire

ADR-0027 rejected CouchDB rev-trees and git on a structural ground: parents
live inside the ciphertext, so a blind server could no longer answer "current
version of record X". **That objection does not reach a CRDT.** The server
keeps a linear per-record log, `seq` still decides order, and `records:fetch`
still returns one version. What changes is what the payload *is*, and what a
client does when the compare-and-swap refuses it.

```text
SD — the only behavioural change on the wire

  today                              with a CRDT
  ─────                              ───────────
  push(expected_seq=7)               push(expected_seq=7)
  <- rejected record_version_moved   <- rejected record_version_moved
  pull                               pull
  gate: parent stale -> fork         merge(local, remote)    // commutative
  keep-both: a new record id         push(expected_seq=8)    // retry
  the user reconciles                <- ok; converged
```

Unchanged: [ADR-0001](../adr/0001-server-never-reads-note-content.md),
ADR-0011, [ADR-0012](../adr/0012-blind-append-only-log.md),
[ADR-0018](../adr/0018-records-on-the-wire.md), the whole backend, and B022's
gate. The retry loop terminates for the same reason keep-both does: the
account enforces the claim, so exactly one writer wins each round.

### Data model

```yaml
note_record:                 # one encrypted blob, as today
  metadata:                  # LWW registers, stamped (hlc, device_id)
    title:      lww          # or its own text CRDT if title merges matter
    pinned:     lww
    archived:   lww
    colour:     lww
    rank:       lww          # the ADR-0015 rank string
    trashed_at: lww
    label_ids:  or_set       # add-wins; a 2P-set cannot re-add
  document:
    block_order: sequence CRDT over block_id
    blocks:
      <block_id>:
        type:       lww      # paragraph | heading | quote ...
        attributes: lww map  # checked, indent, order  (ADR-0007)
        text:       see the granularity decision below
```

`created_at` and `updated_at` stay in the payload; `updated_at` becomes the
max of the two sides.

**The trap to write down before anyone builds this:** `order` and the CRDT
sequence are two orderings over the same lines. ADR-0007 forces document order
to equal view order, because the editor binary-searches its root children and
its selection service has no seam an embedder can replace. So the CRDT
sequence *is* the document order, and `order` survives beside it as "where an
unticked line belongs" — an ordinary LWW register whose colliding values cost
nothing, since a rank the validator refuses is already re-minted
(`checklist_order.dart:352-358`).

### The decision that actually matters: merge granularity

| | approach | merges | effort | dependency |
|---|---|---|---|---|
| A | `y_crdt`, a Dart port of Yjs | characters | large | a thinly maintained port |
| B | `yrs` over FFI, as AppFlowy does | characters | very large | Rust per platform; web means wasm |
| C | a hand-rolled text CRDT | characters | very large | none; the correctness risk is ours |
| **D** | **block-granular**: a sequence over blocks, block text LWW | two lines yes, one line no | medium | **none** |

**D is the only one that fits this project.** The real single-user case is
"two lines added offline on the phone, a different line changed on the
laptop", and D resolves it completely. The case only A–C resolve — two devices
typing in one paragraph — presupposes the simultaneous editing that is out of
scope. Under D keep-both survives as the fallback for the one case it cannot
merge (the same block edited on both sides), so the machinery that exists
keeps earning its place and simply fires less often.

### Format and migration

Through the ladder that already exists,
[ADR-0026](../adr/0026-payload-format-versioning.md): bump
`format {min_read, min_write}`, and an older client quarantines the note
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)) rather than
destroying it. Conversion is lazy, on the first write by a new client. The
cost is that a mixed fleet is partly stalled until the last device updates —
tolerable for a self-hosted app whose devices are all one person's, and a
one-way door.

## The cost most likely to decide it

**Tombstone growth against
[ADR-0016](../adr/0016-snapshot-cadence-and-retention.md).** A CRDT state
carries deleted elements forever. ADR-0016 keeps full history at a
five-second cadence with no supersession compaction. Those multiply: every
retained version is a whole CRDT state including every tombstone, every five
seconds, permanently. A note at Keep's ~20k character limit is ~43 KB of
document JSON today (`SyncDtos.kt`); with CRDT metadata it is larger, and
unlike today's figure it grows with edit count rather than with content.

Garbage collection is the standard answer and it does not work here. The blind
server cannot run it, and a client cannot know whether a device that has been
offline for a month has seen the tombstone yet. This is not a detail to defer
to implementation — it is a structural tension between a CRDT and ADR-0016,
and it has to be resolved before any spike, not after.

## Effort

```yaml
variant_D_block_granular:       # the recommended one, if anything
  stable_block_ids:   1 week    # attribute, normalisation pass, tests
  hlc_and_device_id:  2-3 days
  merge_core:         1 week    # sequence over blocks, LWW registers
  format_v2_codec:    1 week    # the ADR-0026 ladder, lazy conversion
  rewire_sync:        1 week    # merge-on-refusal; retire ADR-0030's hold
  total:              4-5 weeks

variants_A_B_character_level:
  plus_binding:       4-8 weeks   # AppFlowy EditorState <-> the CRDT doc,
                                  # bidirectional; this is the core of
                                  # appflowy-collab, which is Rust
  plus_platforms:     2-4 weeks   # Android, Linux, and web/wasm for U006
  total:              3-5 months
```

For scale: `frontend/lib/sync/` is 48 files and 8,027 lines today, and the
backend sync slice 1,415. A and B reach into the middle of both.

## What was decided

**No CRDT, under this scope.** The problem one solves is rare for one person's
own devices, and the half of it that actually hurt — silent loss — has been
closed since ADR-0027. Nothing in ADR-0002 or ADR-0027 needs revising; both
were right when written and are still right.

Two triggers would change the answer, and naming them is the point of writing
this down:

1. `F032` grows into two people editing one note at the same time. Keep-both
   is not a tolerable answer for that, and a CRDT is the right one.
2. Conflict copies become frequent enough in daily use that reconciling them
   is a chore. The step then is **variant D**, not A or B.

The door is open by construction. ADR-0027: "parents are recorded from
generation 1, so a DAG remains reachable later by relaxing the gate under a
format bump". Nothing here is a one-way street except the format bump itself.

## Outcome

```yaml
decisions:
  - a CRDT is not adopted; keep-both under ADR-0027 stands
  - a CRDT would not need a fork-tolerant wire — the ADR-0027 objection to
    rev-trees does not reach it; only the payload and the refusal path change
  - if one is ever built it is block-granular (variant D), not character-level
  - the blocking prerequisite for any merge is stable block identity, which
    AppFlowy does not persist

adr_revisions_owed: []      # ADR-0002 and ADR-0027 remain correct as written

tasks: []                   # nothing is created; the triggers below are the
                            # condition under which one should be

still_open:
  - how a CRDT state would be garbage-collected under ADR-0016's cadence and
    retention, given a blind server and devices that may be offline for
    arbitrarily long. Unresolved, and it gates any spike.
  - whether stable block ids are worth minting on their own merits, before
    and independently of any merge work — a history view (F028) and a
    within-note search (F022) both want line identity too.
```
