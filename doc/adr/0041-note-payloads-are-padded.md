---
id: ADR-0041
kind: decision
title: Record payloads are padded to a 512-byte floor and Padmé above it
area: encryption
status: accepted
built: full
built_note: >-
  in the core's record envelope (`keepclone-crypto`), for every row the
  sync engine seals; no shell seals a record itself, so every shell's
  rows are padded
decided: 2026-09-16
revised: [2026-09-17]
rationale:
  - id: r1
    kind: logical
    claim: >-
      A delta's size is a function of the edit's shape. Ticking a box,
      changing a colour or pinning is a constant-shape operation with a
      constant, recognisable ciphertext length; typing is another size
      and a paste a third. A whole-snapshot ciphertext said only how long
      the note was. Deltas would say what kind of edit was made.
  - id: r2
    kind: logical
    claim: >-
      A floor of 512 bytes makes every small edit the same length. Padmé
      above the floor bounds the overhead at 12% and needs no bucket
      table, and blurs a checkpoint's size to a handful of buckets.
  - id: r3
    kind: logical
    claim: >-
      The cost lands in bandwidth, about one 512-byte row every five
      seconds while typing; in a padded tail the server compacts behind
      the next checkpoint; in at most 12% on checkpoints; and in about
      twenty lines of core code with one conformance vector.
  - id: r4
    kind: logical
    claim: >-
      Timing, edit count, which record and how many records are not
      moved by padding. Those are the threat model's existing rows and
      stay accepted.
  - id: r5
    kind: preference
    owner: user
    claim: >-
      Every record payload is padded, delta and checkpoint alike, with
      the floor at 512 bytes.
alternatives:
  - name: No padding
    rejected_because: >-
      The server could count checkbox ticks and tell a paste from typing;
      a leak that did not exist under snapshots, added for nothing.
  - name: Powers of two above the floor
    rejected_because: >-
      Up to twice the bytes on a checkpoint, where Padmé's worst case is
      12% and its typical case a few percent.
  - name: Padding deltas only
    rejected_because: >-
      A checkpoint's length tracks the note's length, and one rule for
      every record payload is simpler than two.
  - name: Padding note payloads only
    rejected_because: >-
      Every record is a document with deltas (ADR-0040), so a label's or
      a setting's delta has an edit-shaped length too, and one rule is
      simpler than a list of types.
depends_on:
  - ADR-0040
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0041
binds:
  - core/crates/keepclone-crypto/src/padding.rs
  - core/crates/keepclone-crypto/src/record_envelope.rs
  - core/crates/keepclone-crypto/vectors/padding.json
  - doc/encryption.md
  - doc/security.md
detail:
  - doc/encryption.md
---

# ADR-0041: Record payloads are padded to a 512-byte floor and Padmé above it

Before a record payload is sealed, its plaintext is padded: to 512 bytes
if it is shorter, and to the Padmé length otherwise. The true length is
recoverable from inside the ciphertext. The server sees the padded
length and nothing else about the size.

## Why

[ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md) turns a
note's rows from whole snapshots into deltas, and a delta's length is a
function of the edit. A checkbox tick is one operation of fixed shape;
its ciphertext has one length, every time. So does a colour change, a pin,
a label added. Typing a few words is a different size and a paste is a
third. Unpadded, the server could count ticks and tell a paste from
typing. Under snapshots it could tell only how long a note was, and that
was the accepted row in `security.md`.

The same holds for every record, because every record is a document
whose rows are deltas: renaming a label or flipping a setting is an edit
of fixed shape too.

The floor is what closes the new leak: everything below 512 bytes has one
length. Padmé above it keeps a checkpoint from saying the note's length
exactly, at a bounded cost, with no table of buckets to keep.

## What it costs

| where | cost |
|---|---|
| bandwidth | one 512-byte row every five seconds while typing continuously, about 100 bytes a second |
| server storage | the padded tail is compacted behind the next checkpoint; checkpoints carry at most 12% |
| code | pad before seal, recover the length after open, one bucket function; a conformance vector so every binding agrees |
| documentation | a paragraph in `encryption.md` on the envelope and one in `security.md` on what a length says |

## What it does not buy

The server still sees when a push arrived, how many there were, and for
which record. Those rows in the threat model stand as they are.

## The frame

What is padded is `u32 BE body length ‖ body ‖ zeros`, to the padded
length of four bytes plus the body; the body is the sealed header and the
document's bytes ([ADR-0026](0026-payload-format-versioning.md)). A reader
refuses a length prefix beyond the plaintext or fill that is not zero.
`vectors/padding.json` beside the crypto crate pins the floor, the Padmé
lengths across several buckets and the padded bytes of a few bodies.

## The number

512 bytes is the size below which a delta says nothing. It is worth
holding in a conformance vector rather than a comment: an encoding change
that grows a checkbox tick past the floor would otherwise be noticed by
nobody.

## To change

The floor and the scheme are two constants in the core and a format rung
under [ADR-0026](0026-payload-format-versioning.md), since an older reader
has to know how to strip them.

## Relations

Depends on [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md):
the leak this record closes exists only once rows are deltas, and it
reaches every record because that record makes every record a document.

## Revisions

- **2026-09-17** — The rule covers every record payload, not notes alone,
  because ADR-0040 makes every record a document; the frame is written
  down above. Built in the core's record envelope (`F101`), with the
  vector pinning the floor and the Padmé lengths.
