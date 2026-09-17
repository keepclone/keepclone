# Why a note's body is one text, observed

The evidence behind ADR-0039's 2026-09-16 and 2026-09-17 revisions: what
Google Keep does when two devices edit neighbouring lines offline or drag
the same item, what the block model F097 first built did with the same
edits, and what Loro's undo did over that model. Each is an observation,
recorded where it was made.

## Keep merges characters across lines

Checked by the maintainer on Google Keep, 2026-09-16.

```yaml
note before:   "line1\nline2\nline3"
phone, offline: "Aliane1a\nBlixne2b\nClicne3c"   # a letter typed into each word
web, offline:   deletes line2's text, then backspaces the empty line away
after sync:     "Aliane1aBb\nClicne3c"           # as Keep showed it
```

**A single text CRDT keeps every character the phone inserted**, so on the
same edits it yields `"Aliane1aBxb\nClicne3c"`: the web deleted the
characters `line2` and one `\n`; the phone's `B`, `x` and `b` were never
seen by the web and survive, landing where line 2 was, which is now the
tail of line 1.

**Keep's result lacks the `x`, and that is Keep's.** The maintainer
confirmed on 2026-09-17 that Keep shows `"Aliane1aBb"`: it dropped the
one insert that sat strictly inside the range the web deleted, and kept
the `B` and `b` at its edges. Both results merge characters across the
line boundary, which is the property the revision rests on.

### A known difference from Keep: an insert inside a deleted range stays

F097's convergence test gives `"Aliane1aBxb\nClicne3c"` on both devices,
and Keep gives `"Aliane1aBb\nClicne3c"`. Dropping an insert that lands
strictly inside a range another device deleted concurrently would need,
for each character, the characters it was inserted between, and Loro
1.16.0 does not expose a character's insertion origin. **The maintainer
accepted the difference on 2026-09-17**, for now: the typed character
survives where Keep's would not, which loses nothing the user typed. It
is listed with the other intended differences in
[`doc/differences-from-keep.md`](../../differences-from-keep.md).

## The block model lost the whole line

Reproduced by the maintainer in the editor playground, 2026-09-16, on the
model F097's first pass built (a movable list of blocks, a text per block).
The web's backspace merged block 2 into block 1 by appending its (empty)
text and deleting block 2. The phone's edits sat inside block 2's text
container, which the merged document no longer reaches: `B`, `x` and `b`
were gone on both devices. F097's `tests/convergence.rs` held the same
rule for a deleted block edited concurrently (its D7), and accepted it.

## Loro's undo broke over moved containers

Measured in F097's first pass, Phase A, on Loro 1.16.0. With each block a
map inside a movable list, one undo step holding two or more moves came
back wrong. A probe fuzzed random commits of two to four moves over six
items, 2,000 trials in each mode:

```text
maps in the list, one commit, one undo             432 wrong, 149 panics
maps, one commit per move inside group_start/end   432 wrong, 149 panics
maps, one commit per move, undone move by move       0 wrong,   0 panics
plain values in the list, one commit, one undo       0 wrong,   0 panics
panic site: loro-internal-1.16.0/src/handler/movable_list_apply_delta.rs:117
```

A tick that sank an item with its nested run was several moves in one
step. The first pass worked around it with ids in the list and fields in
a map. The one-text body has no movable list at all: a tick sets an
attribute and moves nothing, and a drag rewrites the moved lines' ranks
(below).

## Keep keeps one copy of an item dragged on two devices

Checked by the maintainer on Google Keep, 2026-09-17, against F097's
second pass, whose drag was a cut and a reinsert of the line's text.

```yaml
dragged on two offline devices:   the item comes out once; the cut and
                                  reinsert gave it twice
dragged on one, edited on the
  other, offline:                 the edit is on the item at its new
                                  place, whichever device dragged; the
                                  cut and reinsert left the typed
                                  characters where the line had been
```

So a checklist line's place is not its position in the text. ADR-0039's
2026-09-17 revision gives each line a rank string as a line attribute:
a drag rewrites ranks and never the text, so two drags of one item
resolve to one place and an edit stays in the characters it was made in.

## Keep keeps a line added under a dragged item with that item

Checked by the maintainer on Google Keep, 2026-09-17, against F097's
third round, whose drag rewrote the rank of every line of the family
and read nesting from position in the rank order.

```yaml
note before:     line1 / line2 (nested 2.1, 2.2, 2.3) / line3
device A, offline: drags line2 below line3
device B, online:  adds "a" between 2.2 and 2.3
Keep after sync:   line1, line3, line2, 2.1, 2.2, a, 2.3
third round:       "a" stays at the old place, nested under line1
```

A drag writes only the lines the dragging device knows; "a" was not one
of them, so it kept a rank between 2.2's old and 2.3's old, and read
from position it belonged to whatever flat line then stood above it. So
a nested line has to name its head rather than follow it by position:
ADR-0039's third 2026-09-17 revision gives a checklist line a key and a
nested line its head's key as `parent`.
