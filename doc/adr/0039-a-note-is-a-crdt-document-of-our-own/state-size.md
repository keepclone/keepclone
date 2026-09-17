# A note's size as a CRDT document, measured

Taken by `F097` on 2026-09-17, on the body ADR-0039's revisions of
2026-09-16 and 2026-09-17 settled: one text, a line's heading, tick,
key and placement (its parent's key and its rank, one value) each a
mark on its `\n`, a checklist ordered by the placements.
Loro 1.16.0 (loro-internal 1.16.0, loro-delta 1.13.0), Rust
1.98.1, native release build on Linux. Loro's encoding does not depend
on the target, so a wasm build writes the same bytes and the native
number is the number.

```sh
cd core && cargo run -p keepclone-document --release --example state_size
```

| measure | bytes | × body | gate |
|---|---:|---:|---|
| body, UTF-8 (40 lines, 9 nested) | 20,410 | 1.00 | |
| full snapshot | 63,335 | 3.10 | not gated |
| checkpoint | 27,667 | 1.36 | ≤ 4× body: **pass** |
| delta stream (1,536 deltas) | 189,213 | 9.27 | not gated |
| one keystroke's delta | 103 | | ≤ 512: **pass** |
| one tick's delta | 144 | | not gated |

The history is the same on every run; the bytes are not quite. Peer ids
are random and so encode at different lengths, and every change carries
its timestamp. Seven runs moved the checkpoint between 27,552 and
27,850 bytes (1.35 to 1.36 times the body), the snapshot between 63,186
and 63,604, the delta stream between 189,203 and 189,255 and a tick
between 143 and 144; a keystroke did not move. Six more runs after the
same round's last editing changes (renumbering, headings, a nested row
as one item) moved the checkpoint between 27,588 and 27,958 bytes (1.35
to 1.37), the snapshot between 63,361 and 63,647 and the stream between
189,201 and 189,254: the same spread, and the table stands.

**The gate passes on both counts.** The checkpoint is 1.36 times the
body against a bound of four, and a keystroke's delta is 103 bytes
against ADR-0041's 512-byte floor, so a keystroke is one padded row. A
tick, which writes one mark whose value names the line's `\n`, is 144
bytes and fits the same row.

**Keys and placements cost about an eighth of the body.** The second
pass measured the same history with neither ranks nor keys (checkpoint
25,033 bytes, 1.23×; snapshot 2.89×; stream 9.03×; keystroke 103; tick
145); the third round, with a rank per line and nesting read from
position, 26,651 bytes (1.31×). A key and a placement are two marks per
line where the third round had a rank and an indent: written when
checkboxes are shown and at every return, the placement rewritten for
the one line a drag moves. The history now also indents every fourth
line and outdents the next, some twenty-five operations more. Against the
third round the checkpoint grew by some 1,000 bytes and the stream by
some 2,600; the keystroke and the tick did not change, since neither
writes a key or a placement.

**Against the block model the first pass measured** on the same history
(checkpoint 28,599 bytes, 1.40×; snapshot 3.08×; stream 8.83×;
keystroke 106; tick 121), the checkpoint is still smaller, the snapshot
a little smaller and the stream larger; the difference was not broken
down by cause. A tick moves nothing now, and is larger all the same: its
mark's value carries the `\n`'s id, a `<counter>@<peer>` string that
for a random 64-bit peer id runs to some twenty characters.

## The gate, and why it has this shape

ADR-0035 sets no number: its bound is per deployment. The gate F097 set
(its D9) asks two things. A checkpoint within a small multiple of the
plaintext keeps a note's stored cost in the order of the snapshot it
replaces, which is the claim ADR-0040 r4 rests on. A keystroke inside
the padding floor means typing costs one fixed-size row a push rather
than growing with what was typed.

## The history

The example replays one history, deterministically, through the same
operations a shell drives (the editor session, not the CRDT directly):

```yaml
typed:     25,450 characters, one keystroke and one commit each; the
           session's clock moves 150 ms a keystroke, so typing falls
           into undo steps the way a person's does (D13)
deleted:   5,079 of them, backspaced one at a time in runs of 5 to 30
operations: 30,660, returns, headings, indents, outdents, ticks, drags
           and marks included
lines:     40, checkboxes shown before the first, so every return mints
           a key and a placement; each written at the end of the last
           unchecked line; every fourth indented under the line above
           it, which gives that line a key, and the line after it
           outdented again, since a return on a nested line gives a
           nested one; every tenth ticked when written (where it
           stands), then unticked and dragged into a random gap, which
           rewrites its placement; every eighth a heading
marks:     one bold stretch per line
edits:     six stretches typed into the middle of earlier lines per
           session, and a run backspaced out of each
sessions:  5, each a new document on a new peer id: the first starts
           the note; the second and fourth catch up from the delta
           stream, the third and fifth open the previous checkpoint
pushes:    a delta every 20 operations, about what a push every few
           seconds carries while someone types
text:      words of two to nine random lowercase letters
```

**The words are random letters on purpose.** Real words encode smaller
than they do: the same history over a vocabulary of 24 real words,
tried on the block model, put the checkpoint at 0.92 times the body and
the full snapshot at 1.98. The numbers above are the less flattering
ones.

The document runs as it ships: character marks expanding after, line
attributes expanding at neither side, timestamps recorded, and the change-merge interval at zero, which keeps
`updated_at` exact at the price of more, smaller changes; the numbers
above include that price.

## What the other numbers say

- **The full snapshot, 3.10×**, is what a device holding the whole
  history stores. It is not what sync carries, and it is the size
  compaction behind a horizon (ADR-0040) exists to bound.
- **The delta stream, 9.27×**, is the sum of every push over the whole
  history, before padding. It is what the server's log holds until a
  checkpoint lets it compact, so retention and the checkpoint policy
  are where it is answered, not here.
- **The checkpoint carries no history.** A document opened from it reads
  the same and cannot merge a delta written against a version before it:
  that import is refused as `BehindCheckpoint`, and
  `tests/sync_surface.rs` holds it. The checkpoint sync carries is cut
  at the horizon instead (`export_checkpoint_at`), so it lies between
  this row and the full snapshot, by how much of the history is younger
  than ninety days; this table does not measure it.

To re-take: run the command, replace the table and the history block,
and restate the verdict. A failed gate reopens ADR-0039's choice of
CRDT; it is not a number to update.
