# The note document

`keepclone-document` is a note as a CRDT document of this project's own
model ([ADR-0039](../../../doc/adr/0039-a-note-is-a-crdt-document-of-our-own.md)):
the model, every editing operation Keep's editor needs, local undo, and
the deltas and checkpoints a sync layer carries. **This page is the
specification of the document and its operations**; what a shell's
screen does over them is
[`mobile/doc/architecture/editor.md`](../../../mobile/doc/architecture/editor.md).

> **What is built.** The crate, its tests and the state-size measurement;
> the facade edits a note through a session and the sync engine carries
> its bytes ([`sync.md`](sync.md)). The shells that render it are the
> tasks that follow.

The crate is reviewed by hand and headless in the
[document playground](playground.md); intended differences from Keep
are listed in [`doc/differences-from-keep.md`](../../../doc/differences-from-keep.md).

```text
CD  the crate, and what reaches what

  model      Note and its fields, FieldWrite, CopyOrigin, CopyCause,
             BrokenNote, Line, Heading, Key, LineAttribute, RichText,
             Mark, Order, Checklist (a view), Anchor,
             AttachmentRef                             plain values
  rank       Rank (a note's), rank_between (a checklist line's),
             RankError: ADR-0015's rank strings
  document   trait Document: reads, one read per field, the field
             write, primitive writes on the body, commit, undo groups,
             the sync surface                          no editing rule
  copy       mark_as_copy, rewrite_attachments: what a fork's copy
             carries, as plain trait calls             no editing rule
  editor     every operation below, over &mut D        the rules, once
  marker     markers after leading spaces, their arithmetic
  session    Session<D>: pending toggle, armed automatic edit, the
             typing step, anchors; what a shell drives
  loro/      LoroDocument, the one implementation; registers.rs, a
             note's fields as registers                the only module
                                                       naming `loro`

  session ──▶ editor ──▶ document ◀── loro/            (trait impl)
     └──────────┴───────────┴──▶ model ──▶ rank ◀── editor
```

**The editing rules are written once, over the trait** (ADR-0039 r6).
What a return does on a marked line or which lines a tick carries lives
in `editor`; `Document` is only what a CRDT provides: insert and delete
body characters, a character mark on or off, one attribute of one line,
commit, undo, bytes. A second CRDT behind the trait is a sibling of
`src/loro/`, not a second editor.

## The model, as built

```yaml
Note:
  title:        String; one line, no marks
  pinned, archived, show_checkboxes:
                bool                                       # fields, each a
  colour:       Option<String>, any text, verbatim         # register (below)
  rank:         Rank (ADR-0015); every note has one
  created_at:   i64 seconds; every note has one
  trashed_at:   Option<i64> seconds (ADR-0013)
  copy:         Option<CopyOrigin {of: note id, cause: Horizon |
                DeletedElsewhere}> (ADR-0027)
  labels:       set of label ids, add-wins
  attachments:  set of AttachmentRef {hash, mime, width?, height?},
                add-wins, keyed by hash
  lines:        Vec<Line>, in text order; empty for an empty body
  newline_keys: Vec<u64>, the key each line's \n mints, read in one pass;
                what a keyless checklist row is named by
  updated_at:   Option<i64> seconds: the newest change that is not a
                change of place; read, never written (D8)
Line:           the characters before a \n, and what that \n carries
  text:         RichText: spans, each {text, marks {bold, italic, underline}}
  heading:      None | One | Two
  checked:      bool
  key:          Option<u64>: what lines placed under this one name it by
                (D19); None while checkboxes are hidden
  parent:       Option<u64>: the key of the line this one is placed under;
                None for a flat line
  rank:         Option<String>: its place among the lines under the same
                parent (D16). parent and rank are one attribute, the
                placement; None while checkboxes are hidden
Order::of(lines): the checklist's order (below): the sequence, the flat
                lines, each line's parent, children and family head
Checklist:      a view read off the lines in the order, never stored (D6)
  unchecked:    [ChecklistItem {line, id, parent?, context}]; parent is
                the flat line whose family a nested row renders in; id
                names the row across edits (below)
  checked:      [ChecklistItem {line, id, parent?, context}]; a context
                row shows an unticked parent above its ticked nested
                lines, under its line's id
Anchor:         an opaque caret that survives an import (D14)
reads:
  Note::plaintext():  the lines joined by \n, the final \n left off;
                      markers included; all search gets (D10)
  Note::is_empty():   no title, no characters, no attachment; labels,
                      pin, colour and empty lines are not content
                      (Keep's discard rule)
```

**Every line ends in its own `\n`**, the last one included, so a body
is either empty, with no lines, or ends in `\n`. A merge in which one
device deleted the last line, `\n` included, while another typed into
it leaves a last line with none, until the next body write gives it
one ("The checklist's order", a key). A line's attributes
belong to the `\n` that ends it. A new note's body is `"\n"`: one empty
line. An empty body is what removing the last item leaves (D12).

**Positions are body positions** counting Unicode scalar values from
the start of the body, `\n`s included, on the trait and in every
operation. A caret stands at most before the final `\n`, at 0 in an
empty body, so no text operation can reach or delete it: a range past
it is `RangeOutOfBounds` and writes nothing. **Whole-line writes touch
only their own lines**: a line deleted takes its characters and its own
`\n`, a line inserted after the last goes after the final `\n`.

**A nested line names the line it is placed under** (D19), by that
line's key, in its placement. A flat line's **family** is itself and
every line rendered nested under it, ticked or not; a nested row's
family is itself (D24).

**A note's fields are typed, and each is stored as a register**
(ADR-0039 r23, "The note's fields"). `src/loro/registers.rs` is the one
place a register becomes a field: every read applies the field's rule,
and a write names the field with a value of its type
(`FieldWrite::Pinned(true)`, `FieldWrite::Rank(rank)`, ...). Nothing
outside `src/loro/` names a register.

```yaml
field            stored as               absent            broken (BrokenNote)
pinned, archived,
 show_checkboxes Bool                    false             any other value
colour           text, verbatim          None              never; any other value
                                                           reads None (ADR-0033 r5)
rank             text                    broken            not text, not a Rank
created_at       I64                     broken            not an integer
trashed_at       I64                     None              not an integer
copy_of +        two texts; the cause    both: None        one alone, not text, an
 copy_cause       horizon or                                unknown cause
                  deleted_elsewhere
```

**A read of a broken field answers `BrokenNote`**, naming the field and
the rule and never the value; `Document::note` and every field read do,
and `Document::check` reads every field and no text, for a sync layer to
ask of a pulled note before it stores it. It is a bug wherever it is
met, never read as a default. A register under a name no field has is
never read.

**A `Rank` is a rank every other can be minted against**: made by
`Rank::between`, `Rank::before_all`, or `Rank::parse` of a stored
value, which refuses one empty, written outside `a`-`z` or ending in `a`.
So `Rank::before_all` never refuses a stored note's rank. A checklist
line's rank stays an `Option<String>` (D16).

**`LoroDocument::new(peer, at, rank)` is the one way to make a note**:
the body's `\n`, then the creation date and the rank in a commit outside
undo, so a new note has nothing to undo and no undo takes either field
away. `LoroDocument::blank` holds no field and is only what another
device's note is imported into.

**A register is last-writer-wins by Loro's own order**, Lamport clock
then peer id (ADR-0039 r15). Every device resolves a concurrent write
the same way; a write made later by wall clock, on a device that had
seen less, can lose.

**A colour or a trash stamp of `None` is a register removed from the
map**, not a value meaning "none": restoring a note takes `trashed_at`
off (ADR-0013) and the palette's Default takes `colour` off. A removal
is a write like any other in that order, so a removal against a
concurrent set lands on one of the two on every device, whole. A flag
written `false` is stored as `false`; an absent flag reads the same.

## Why one text

The first pass built a movable list of blocks, each with its own text.
ADR-0039's 2026-09-16 revision replaced it, and the evidence is in
[`one-text.md`](../../../doc/adr/0039-a-note-is-a-crdt-document-of-our-own/one-text.md):

```yaml
merge:     Keep merges characters across lines; one text does too, and
           the block model lost every edit made to a line joined away
editable:  one text is one native editable, so selection, composition
           and spellcheck are the platform's (r12)
undo:      Loro's undo broke over several container moves in one step;
           with a tick that moves nothing, only a drag moves, and a rank
           on each line serves it without a movable list (r13)
```

**The price is that a line has no identity beyond its characters and,
while checkboxes show, its key.** Its place in a checklist is a
placement, so a drag moves no text; the one edit that moves text into
that order is hiding checkboxes, which is where its accepted anomaly
comes from (below). Do not add a movable list back to buy identity: it
is the structure whose undo broke.

## How a note sits in Loro

```yaml
root containers, reached by name (shared by construction):
  title:        LoroText
  meta:         LoroMap, register name -> value: pinned, archived,
                show_checkboxes, colour, rank, created_at, trashed_at,
                copy_of, copy_cause (src/loro/registers.rs)
  labels:       LoroMap, "<label id>/<tag>" -> true
  attachments:  LoroMap, "<hash>/<tag>" -> {mime, width?, height?}
  body:         LoroText
body marks:
  bold, italic, underline:   value true; ExpandType::After
  heading, checked, key, placement:
                             over exactly one \n; ExpandType::None;
                             value {value, line: "<counter>@<peer>"}
                             where value is 0|1|2, a bool, the key's
                             i64 bits (0 for none), and a map {parent:
                             i64 key or 0, rank: string or ""}
token:  "<lamport:010>.<peer>.<n>"    a set tag (src/loro/tags.rs): the
        lamport it is written at, zero-padded so string order is
        lamport order; the peer; a counter keeping two tokens of one
        change apart
```

`LoroDocument::new(peer, at, rank)` commits the body's `"\n"` before its
undo stack exists, then the creation date and the rank outside undo, so a
new note has nothing to undo. Loro merges the two commits into one change
(same peer, same second), so the creating change carries all three. The
peer id is a required
constructor parameter on both document types, so no operation can be
stamped before the identity exists; a test that has to run both orders
of a tie passes the ids it wants, like every other caller.
`export_snapshot()` is inherent and not on the trait: only the
state-size measurement reads it.

### A line attribute is a mark on its `\n` that names that `\n`

This is the carrier as built, and the two traps below are why it has
this shape. **Writing** an attribute marks the one `\n` that ends the
line with `{value, line}`, `line` being that `\n`'s own character id.
A default is written as a value (`0`, `false`, `""`) and never as an
unmark, and the editor writes only the attributes that differ.

**Reading** goes per key over each maximal run of characters that carry
one identical value:

```yaml
a run holding one \n:       that \n takes the value when the value names
                            it, or names a \n no longer in the body (the
                            case an undo-restored \n reaches); when the
                            value names another \n still in the body,
                            the default
a run holding several \n:   only the \n whose id the value names takes
                            it; the others read the default
characters that are not \n: never read for a line attribute
absent or null:             the default
a rank rank_between refuses as a bound (outside a-z, ending in a, ""):
                            no rank, so nothing malformed is minted from.
                            Test data ranked "a" lands by the unreadable
                            read, not where it was written
```

**Why a lone `\n` does not take a value that names a `\n` still in the
body: a later write leaves part of a raced range behind.** A `\n`
inserted concurrently inside a line's mark reads the default while the
run names the other `\n`. A later write of that line's attribute marks
its own `\n` alone, and what is left of the old range holds the
inserted `\n` by itself. From `milk`, `eggs`: one device ticks `milk`
while the other types `new` and a return beside it; read "whatever its
id", Untick all or an untick of `milk` would leave a tick on `new`, or
on `milk` itself, by where the return was typed and by peer order. The
value names `milk`'s `\n`, which is still there, so the lone `\n` reads
the default. An undo-restored `\n` is told apart by the id: its value
names the `\n` the undo replaced, which is gone. So is a row one device
rewrites while the other ticks it: the value names the deleted `\n`,
so the new one takes it by peer order, as
`a_tick_stays_on_a_kept_row_and_goes_by_peer_on_a_rewritten_one` pins.

Each half has a test that fails without it:

```yaml
the id check, several \n:
  text_typed_beside_a_newline_while_it_is_marked_elsewhere_stays_plain
the gone half, one \n (the lone \n reading only its own id):
  14 tests: the undone-join, undone-deletion, undone-hide and
  undone-cross tests of tests/undo.rs (8),
  an_undone_join_brings_the_line_back_with_its_attributes of
  tests/document.rs, 3 of tests/checklist.rs, 1 of tests/content.rs
  and the one-undo-step test of hide_untick_paste_in_one_read.rs
the still-in-the-body half, one \n (reading it whatever its id):
  tests/a_line_attribute_stays_on_its_line.rs, every attribute, both
  layouts, both peer orders, Untick all and the single untick
```

A drag no longer deletes text, so its undo does not reach the gone
half. **It misreads one case, two anomalies at once:** a `\n` inserted
concurrently inside a mark whose own `\n` was later deleted (the value
names a gone `\n`, so the lone `\n` takes it), or restored by an undo
while so disturbed. It is accepted.

**The read pays one id per `\n` that carries a lone value**, looked up
once however many keys ask (`NewlineIds` in `loro/body.rs`): the same
lookup `newline_keys` makes per `\n`. The set of every `\n`'s id is
built only when a lone value names another `\n`, after a race or an
undo. Measured on a 1,000- and a 2,000-line checklist, keyed, ranked,
every other line ticked (`long_checklist_cost.rs`, "read, checklist",
release, the median of three runs of the median of five, before and
after alternating, a shared host at load 3-5):

```text
                 lines()    lines()    extra     newline_keys()
                 before     after
1,000 lines      3.07 ms    4.01 ms    0.94 ms   0.89 ms
2,000 lines      6.57 ms    8.55 ms    1.98 ms   1.91 ms
```

The extra cost is about one `newline_keys` pass (3 to 5 percent over
it at the medians), every run after slower than every run before, and
2,000 lines cost about twice 1,000. At load 6-11 the figures moved by
up to half from run to run, more than the difference they measure;
compare at low load.

### A mark's range takes in text typed concurrently at its edge

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/body.rs
```

`ExpandType::None` holds only for text typed *after* the mark is seen.
A mark's two anchors are elements of the sequence beside the range, and
an insert made concurrently at either boundary interleaves with them by
peer id, so it can land inside. Probed on Loro 1.16.0 from `"ab\ncd\n"`
with `heading` on the first `\n`, in both peer orders:

```text
b inserts "new\n" at the start of line 2    "\nnew\n" all read heading 1
b inserts "Q" at the start of line 2        "\nQ" marked
b inserts "P" at the end of line 1          "P\n" marked
```

**So a plain mark on the `\n` is not a line attribute**: a return typed
at the start of a line while the other device ticks the line above
comes out ticked on both devices. That is why the value names its `\n`
and a run holding several reads only for that one. Characters that are
not `\n` never matter, since nothing reads them for a line key.

### Loro's undo re-inserts deleted text under new ids, marks included

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/body.rs
    - core/crates/keepclone-document/src/editor.rs
```

Deleting a `\n` and undoing it gives back a `\n` with a *new* character
id (`2@peer` became `9@peer` in the probe), carrying the marks the old
one had, their values unchanged. **So a map from a `\n`'s id to its
attributes, the plan's named fallback, loses the attributes of every
line an undone join, line deletion or drag brings back.** A mark comes
back with the text, and the one-`\n`-per-run rule reads the restored
`\n` even though its value names the old id, since that id is no
longer in the body. Do not key anything
durable by a character id that an undo can re-create.

### An undo's restoring mark spills onto a `\n` typed concurrently at its edge

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/body.rs
```

Loro undoes a mark by writing a mark: `null` where the key was absent,
the old value where it was not (inferred from the probe, not read in
Loro's source). That write interleaves with a concurrent edge insert
like any other mark. In
`an_undone_join_restores_its_lines_against_a_return_typed_at_the_seam`
the phone joins "rope" onto "pegs", the laptop imports it and types a
return and "s" at the seam, the phone undoes. Both devices converge
and "pegs" and "rope" are restored, but the laptop's new line read
`("s", None, checked, flat)` with the phone on peer 1 and
`("", Two, checked, nested)` on peer 2: a key the undo re-wrote can
read its default on the new line. The test asserts the two restored
lines and not the new one.

**Writing a default onto every new `\n` would not fix it**: Loro's
delta shows one winner per key, so a spilled *value* hides the new
`\n`'s own value the same way. No fix inside that was found; it is an
accepted anomaly (below).

### Loro's Map is last-writer-wins per key, so a set is never one key per id

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/sets.rs
    - core/crates/keepclone-document/src/loro/tags.rs
```

A `LoroMap` delete is a value like any other, ordered against a
concurrent set by lamport and peer. One key per label would make an add
on one device against a remove on the other a coin toss; ADR-0039 says
the sets are add-wins. So a set is an **observed-remove set of tagged
keys** (D2):

```text
add(id)      one new key "<id>/<tag>", the tag a fresh token
member(id)   some key "<id>/…" exists; split on the last "/", so an id
             may itself contain "/"
remove(id)   delete every "<id>/…" key this document holds now, read
             from its own state and never from a caller
```

No two writers share a key, so the per-key rule never decides anything:
a concurrent add carries a tag the remover never saw and survives.
Deleting a key the remover has not observed would make it remove-wins.
An attachment's add carries its reference as the value; a hash added
twice with different dimensions is one member reading its newest add
(the largest tag), and the list reads in the order of each hash's first
add (D2a).

### Mark expansion and timestamps are not saved in the document

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/loro/body.rs
```

Three settings are runtime configuration Loro does not serialise, so
`configure()` applies them to every `LoroDoc` the crate opens, new,
blank or imported. A document opened any other way expands marks, and
so edits, differently from one that was.

```yaml
config_text_style:     bold, italic, underline ExpandType::After (a
                       character typed at the end of a bold run is
                       bold, here and on the device receiving it);
                       heading, checked, key, placement
                       ExpandType::None.
                       A style key containing ":" panics
set_record_timestamp:  false: every commit carries the caller's
                       stamp (stamp_commits_at), and an unstamped one
                       the newest the document holds; no clock is read.
                       updated_at reads the stamps (D8)
set_change_merge_interval: 0; see the next heading
```

An `unmark` stores `null`, so a character mark is read as on only where
its value is `true`, and a line key's `null` reads as the default.

### Loro merges a peer's changes within an interval under the first timestamp

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
```

Consecutive changes of one peer within the change merge interval —
1,000 seconds by default — become one change stamped with the *first*
change's timestamp. `updated_at` reads change timestamps (D8), so at
the default it would lag an edit by up to that long. The crate sets the
interval to 0, which still merges changes inside the same second. The
price is more, smaller change headers; the state-size measurement runs
with it on. This is not the undo manager's merge interval, which is a
different setting (see Undo).

Loro merges two changes only when their commit messages are equal too
(`Change::can_merge_right` in loro-internal 1.16). A change of place
carries a message of its own and an edit none, so an edit made in the
same second as a move, before it or after it, stays a change of its
own and keeps its time (*A change's timestamp is also where the horizon
cuts*, below).

### Loro's cursor positions and text deltas count events, not characters

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/loro/body.rs
    - core/crates/keepclone-document/tests/text_changes.rs
    - core/crates/keepclone-document/Cargo.toml
```

`LoroText::get_cursor` takes and `LoroDoc::get_cursor_pos` returns an
*event* index, and the `Retain` and `Delete` steps of a text delta Loro
reports count in the same unit. It equals a Unicode index only while
loro-internal's `wasm` feature is off; with it on, it counts UTF-16
units, which differ after any character outside the Basic Multilingual
Plane, an emoji for one.

Every position crossing a cursor goes through
`convert_pos(…, PosType::Unicode, PosType::Event)` and back, in
`anchor`, `resolve` and `character_id`; a raw index would pass every
native test and still be wrong in a build with the feature on. A delta
has no such conversion: `text_edit` copies Loro's counts, so it is
right only while the feature is off in every build, the browser's too.

Two things hold that today:

- **Cargo refuses the feature.** loro-internal 1.16.0's `wasm` feature
  asks for `wasm-bindgen = "=0.2.100"`; `Cargo.lock` holds 0.2.128, and
  the document crate's `wasm-bindgen-test = "=0.3.78"` asks for exactly
  0.2.128, so no update can move the lock back. Any crate in the
  workspace that turns the feature on gets a resolution error from
  every `cargo` command.
- **The wasm run fails on the unit.** `tests/text_changes.rs` asserts
  the counts past astral characters, for an import and for a local
  commit, natively under `cargo test` and on `wasm32-unknown-unknown`
  under `wasm-pack test --node` (`doc/toolbox.md`). This is the guard
  left once a Loro release drops that exact pin.

The wasm run resolves the document crate's features alone, not unified
with the browser binding's. A crate added to `keepclone-wasm` alone
that turned the feature on would not reach the run; it would reach the
resolution error above while the pin holds. The same toolbox row
says how to ask which of loro-internal's features the browser build
turns on.

### A received note opens blank, never as a new note

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
```

`LoroDocument::new(peer, at, rank)` writes the body's final `\n` under its own
peer. Importing another device's bytes into it gives the body **two** final
`\n`s from two peers, and an extra empty line on both devices once they
sync. What another device's checkpoint or deltas go into is
`LoroDocument::blank(peer)`, which writes nothing; `from_checkpoint` uses
it. Its body is empty until they arrive, and typing into it writes a
`\n` of its own, as typing into any empty body does.

### A peer id is minted once per device and never leaves it

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/loro/map_record.rs
    - core/crates/keepclone-sync/src/peer.rs
    - core/crates/keepclone-sync/src/engine.rs
```

Loro draws a random peer per `LoroDoc`, and a device that took it would
appear as a new peer on every load that writes: the version vector grows
by an entry per edit session, and nothing reclaims one — a cut and a
note's horizon compaction both carry the whole peer set through. So the
peer is a random `u64` minted once per account per device, kept in that
account's local `meta` row (`crates/keepclone-sync/src/peer.rs`) and read
by the engine at open. The row reads `"<settings id> <decimal peer>"`: it
names the account it was minted for, and an account that finds another
account's row there mints a fresh peer rather than adopting it.

Four ways to "tidy" this are wrong, and all four look like fixes.
**Restoring a random peer per document** — dropping the parameter, or
defaulting it — reinstates unbounded growth on every record on the wire
and on the server. **Deriving it instead**, from the account's `id_key`,
from the device id or from the token, looks tidier and is the worst of
the four: the reader this is measured against holds the account's keys
and its data, and the devices record maps a device id to a device *name*,
so a derivable peer lets them attribute every operation in every note to
a named device. **Dropping the account tag from the row**, which reads
like a redundant prefix on a value that never leaves the device, lets a
second account on that device write under the first one's peer and
correlates the two — the one thing a per-account peer exists to prevent.
**Publishing the peer-to-device link** in the devices record, to let the
UI name which device won a tie, hands the attribution over by another
route. A device knows its own peer and no other, and that is the point:
the accepted cost is a pseudonym, not a name. So a UI may say *this
device* or *another device*, and can name neither; naming one is a
product decision for a later task, weighed on its own, and nothing here
enables it. It is a cost raised rather
than a defence — evidence from outside the account attributes a peer
anyway — and [`doc/security.md`](../../../doc/security.md), "Known
residuals", is where that is written down; do not restate it more
strongly here or anywhere else.

## The operations

Every operation is a function in `editor` over `&mut D` and a method of
the same name on `Session`, returning `Edit {changed, automatic,
caret}`; `caret` is set where the operation decides where the caret
goes. Four rules hold for all of them:

- **One operation, one commit, one undo step.** The exceptions are the
  two automatic edits below, each a second commit of its own, and
  `remove_labels`, a commit per id it takes off, which the session
  holds in one undo group so it stays one undo step. Three writes of
  the session are no operation, each a commit outside undo: its untick
  of a ticked item holding an unticked row (Checkboxes), after an
  import, undo or redo; `strip_labels`, a purge taking a label's ids
  off an open note; and `write_trash_stamp`, a Trash or Restore of an
  open note. Two operations are a commit outside undo too, because an
  undo of either would leave a picture's bytes and the note that names
  them apart: `add_attachment`, whose bytes an undo would leave named
  by no note with no delete owed, and `remove_attachment`, whose bytes
  go with it.
- **An operation that would change nothing writes nothing** — no commit,
  no undo step — because every change is a delta another device has to
  receive.
- **Validate before writing.** An error (`RangeOutOfBounds`,
  `NoSuchLine`, `NoSuchGap`, …) means nothing was written.
- **A line is placed by one write.** Wherever an operation puts a line
  in the checklist, it writes that line's placement whole, and the key
  of the line it goes under first where that line has none.

A shell drives the `Session`, never `editor::*` directly: the session
holds the state below that the document cannot.

### Text and marks

```yaml
insert_text(at, text):  the characters at the caret, carrying the marks
                        of the character before (expansion), with the
                        session's pending toggle forced over the typed
                        range in the same commit. A \n in the text
                        splits the line as a return does, without a
                        marker's continuation; a \n carries no mark
delete_text(range):     empty range writes nothing. A \n in the range
                        joins its lines, and the line left keeps the
                        FIRST line's attributes (D7). A row a deleted
                        line's key named reads by the unreadable read,
                        which can put it under a ticked item; that item
                        is unticked in the same commit (Checkboxes)
toggle_mark(range, mark): on unless every character of the range
                        carries it, then off; \n passed over. An empty
                        range is the session's pending toggle
clear_marks(range):     every mark off; plain text writes nothing
```

**Deleting a whole line selected from its start hands its attributes
on.** The range starts in that line, so it is the first line of the
join: selecting "eggs\n" in a checklist and deleting it leaves the next
line ticked if "eggs" was. That is the join rule read literally, and
unconfirmed as product behaviour. A selection over an empty line's `\n`
keeps it too; only the backspace and forward delete below let an empty
line simply go.

**No character mark is read on a `\n`**, and typing at the end of a bold
run is bold while the next line's first character is not.

**The pending toggle** is the session's, never the document's. Bold
pressed under a caret changes what the next insert at that caret
carries, forced on or off whatever expansion gives; the insert after it
follows expansion, so it stays bold. Any other operation and
`caret_moved()` forget it. A button's state (`mark_is_on`) is, over a
range, whether every character of it but its `\n`s carries the mark;
under a caret, the pending toggle if there is one, else the mark of the
character before.

### Return: `split_line(at)`

```text
anywhere                   the line before the caret keeps its
                           attributes
  inside the characters    both lines take the line's heading (D22, F
                           5.1), in either mode
  at the very end          the new line has no heading (confirmed on Keep)
  checkboxes hidden        the new line has no other attribute
  checkboxes shown         the new line is ticked when the item is (the
                           maintainer, as Keep), with a key of its own
                           and a placement next to the item (below); at
                           offset 0 the line above alike
at offset 0 of a line      the empty line goes above with no heading; the
  with characters          line keeps its own attributes
"  - " and nothing else    the spaces and the marker go, no line is
  (any marker, any caret)  inserted: the list ends, caret at the line's
                           start (D4). How many characters go is
                           `marker::removed_by_return`, the function a
                           shell asks before it draws the return
"  2. two|three", caret    two commits: the return alone; then,
  at or past the marker    automatic, the leading spaces, the next marker
                           and the renumbering below
"- milk", caret inside     an ordinary return: "-" / " milk"
  the marker
checkboxes shown           markers are not read: always the first rows
an empty body              the first line's \n is written first, in the
                           same commit
```

**Where the new line is placed while checkboxes show** (4.1, C, D20):

```text
at the very end of an item   the new \n goes after the item's \n, which is
                             not written; the new line takes a key and a
                             placement:
  with lines under it (C)      first under the item, so it renders right
                               below it, above its first nested row
  otherwise (4.1)              right after the item among its siblings,
                               under its parent: nested after a nested
                               row, flat after a flat one
inside an item               the item's attributes, key included, go onto
                             the inserted \n before the caret; the tail,
                             on the item's own \n, takes a key derived
                             from the inserted \n's and is placed as at
                             the end
at offset 0                  the empty line above takes a key and is
                             placed right before the item among its
                             siblings; the item is not written
```

A pasted `\n` (`insert_text` with a line break) makes its lines the same
way, placed one after the other, each a key of its own, and inside a
heading's characters each keeps the heading. Pasted at the end of an
item with lines under it, the first pasted line extends the item and
each further one becomes a nested item at the top of its nested items,
in the order pasted (the maintainer).

```text
2. two|three               2. two          undo ▶  2. two
3. four       ──return▶    3. three                three
  3. other                 4. four                 3. four
                             3. other                3. other
                                           undo ▶  2. twothree / …
```

### Markers, and the backspace that takes an automatic edit back

**Markers are text on the line** (D4, `editor-screen.md`: "A list marker
is text on the line"). `• `, `* `, `- ` and `N. ` are recognised after
any number of leading spaces, not tabs, and never while checkboxes are
shown.

```yaml
continued:     "• ", "* ", "- " as the same glyph; "N. " as N+1, with
               "007. " read as 7; the new line starts with the same
               leading spaces
renumbering:   the consecutive lines below numbered at the same leading
               spaces are walked from the new number (E): a line whose
               number is not past the one above it, as renumbered, counts
               one further on; the first whose number already is stops
               the walk, as does the first line not numbered at those
               spaces. "9. a|" above "10. b" gives "10. ", "11. b";
               "2. b|" above "4. c" gives "3. " and leaves "4. c"
ended:         the backspace right after a continuation, or a return on a
               line of only spaces and a marker, removes the spaces and
               the marker together and leaves an empty line (the
               maintainer, 2026-09-17)
after commit:  numbers are only text. Deleting a line from the middle
               of a numbered run leaves the gap, as Keep does
```

**Enter, Enter, Backspace after a numbered item keeps the later
number**, an intended difference from Keep (B4.1,
`enter_enter_backspace_after_a_numbered_item_keeps_the_later_number`):

```text
1. a              1. a             1. a            1. a
2. b|  ──Enter▶   2. b   ──Enter▶  2. b  ──Bksp▶   2. b|
3. c              3. |             |               4. c
                  4. c             4. c
                                                   Keep: 1. a / 2. b /
                                                   3. / (empty) / 4. c
```

An automatic edit is a change the user did not type. There are two,
each committed separately from what triggered it:

```text
"*" then " ", only spaces     commit 1: the space, as typed
  before the star             commit 2 (automatic): "*" becomes "•"
                              "- " and "1. " stay as typed; a pasted
                              "* " is not converted
return continuing a marker    commit 1: the return alone
                              commit 2 (automatic): the leading spaces,
                              the marker and the renumbering below
```

`Session::backspace(caret)` with a collapsed caret:

```text
armed               undo() once, disarm
caret at line start join_with_previous
otherwise           delete the character before the caret (typing)
empty body          caret 0 writes nothing; any other is RangeOutOfBounds
```

**Every other operation disarms**, and so do `caret_moved()`, which a
shell calls for a caret move no operation caused, and a typed
character. The state lives in the session because the document cannot
tell it from nothing: type a character and delete it, and the note
reads the same.

```text
"  *" then " "        ▶ "  • |"                 backspace ▶ "  * |"
"  * hello|" return   ▶ "  * hello" / "  * |"   backspace ▶ "  * hello" / "|"
"  * hello" / "  * |" return                              ▶ "  * hello" / "|"
"1. milk|" return     ▶ "1. milk" / "2. |"      backspace ▶ "1. milk" / "|"
"• |", caret moved    backspace ▶ an ordinary backspace
```

After the backspace the empty line stays; one more undo rejoins the
lines.

**The backspace leaves a redo**: being an undo, it puts the automatic
edit on the redo stack, and a redo re-applies it (the spaces, the marker
and the renumbering, never the return). Dropping that entry would need
the undo manager's callbacks; nothing observed makes it worth it.

### Backspace at a line's start: `join_with_previous(line)`

```text
checkboxes hidden   joins onto the line above: its \n is deleted and the
                    survivor, which ends on the joined line's \n, is
                    given the first line's attributes (D7). The first
                    line writes nothing
  the line above    that line simply goes: its \n is deleted, no
    has no          attribute is written, and this line keeps its own
    characters      (F 5.2, D7)
checkboxes shown:
  a ticked line     nothing, flat or nested, empty or not
  an unticked       outdents, and nothing else
    nested line
  an unticked flat  joins onto the item above it in the unchecked view,
    line            read in the order (D15); none above writes nothing
    that item is    the join above; the survivor takes that line's
    the line above  attributes, its key and placement included
    in text
    otherwise       a cut: this line's characters, marks kept, are
                    deleted with its \n and re-inserted at the end of
                    that item, in one commit; that item keeps its
                    attributes
  lines under the   placed under the family head of the line left,
    removed line    after the lines already there (D23)
```

```text
H1 Title         H1 Title                  (F 5.2, confirmed on Keep;
H1 |       ──▶   text                       Delete at the empty line's
text                                        end gives the same)
```

Keep was observed on an empty ticked item: selecting its text and
backspacing leaves it, and further backspaces do not remove it; its X
does. That a ticked line with characters writes nothing either is a
maintainer-confirmed default. The cut is not character-level under
concurrency: an edit made at the same time to the cut line lands where
the line was.

### Forward delete: `delete_forward(caret)`

`Session::delete_forward(caret)`, the Delete key under a collapsed caret
(D21):

```text
inside a line                      deletes the next character, as typing:
                                   grouped into the typing step
at a line's end, checkboxes shown  nothing, whatever the next item, ticked
                                   or not
at a line's end, checkboxes hidden joins the next line onto this one, as
                                   the backspace at the next line's start
                                   does: this line's attributes, or, when
                                   this line has no characters, it goes
                                   and the next keeps its own (F 5.2)
at the body's end, or empty        nothing
```

A join or a no-op runs as an operation: it ends the typing step and
disarms the armed automatic edit, which only a backspace takes back.

### Headings: `set_heading(line, level)`

The markup row's H1, H2 and Aa. **Pressing the level a line has returns
it to none**, so a heading is a switch; `Heading::None` on a line with
none writes nothing. A heading survives showing and hiding checkboxes
(`editor-screen.md`, "The box is additive").

### The checklist's order: keys and placements

**While checkboxes show, a checklist reads in the order its keys and
placements give** (D16, D19, ADR-0039 r19-r21). Each line carries a key
and a placement on the carrier above; `src/rank.rs` ports the Dart
client's `rankBetween`, examples, refusals and properties included
(`tests/rank.rs`).

```yaml
a key:         64 bits, minted from the identity of the line's own \n
               (FNV-1a over its peer and counter, never 0), so two
               devices showing checkboxes offline mint equal keys and no
               random source enters the crate. The tail of a split inside
               an item takes a key derived (splitmix64's finaliser) from
               the key of the \n the split inserted, since the item's key
               may have been minted from the \n the tail now stands on.
               A last line with no \n (a merge leaves one: a device
               deletes the line, \n included, while another types into
               it) is given its \n before its key is minted from it, by
               the show and by every operation that mints a key
a placement:   {parent, rank}: the key of the line it is placed under, or
               none; a rank among the lines placed under the same parent
the order:     model::Order::of(lines). Flat lines by (rank, text index);
               after each, depth first, every line placed under it, each
               set of siblings by (rank, text index). Total, the same on
               every device, every line exactly once
unreadable:    a line with no rank, or whose parent no line holds, takes
               the placement of the nearest readable line above it in
               text and sorts right after it; none above: flat at ""
a shared key:  names the first line in text holding it; the other reads
               as holding none (two returns inside one item on two
               devices copy the key)
a cycle:       lines naming each other round: the first of them in text
               reads as flat
the view:      one level. Every line under a flat line is a nested row of
               that line's family, whatever depth the data gives it;
               ChecklistItem.parent is that flat line (Order::head)
one reader:    Body reads the order for every checklist rule: family,
               the item above, the drag's rows, indent's line above, a
               return's neighbours. Indices on the API stay text indices
hidden:        with checkboxes hidden Body::order is the text order and
               nothing reads or mints a key or a placement
minting:       a rank between the two neighbours among the siblings, by
               rank_between; several are spread by halving
ties:          two devices minting between the same neighbours write
               equal ranks. The operation that next places a line between
               tied (or rankless) lines re-ranks them, in order, together
               with what it places, between the last rank below and the
               first above, in the same commit
```

### A line's placement is one value

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/editor/ranks.rs
    - core/crates/keepclone-document/src/loro/body.rs
```

**Parent and rank are one mark value, a map, written whole.** Two
devices placing one line concurrently resolve that one value by Loro's
order, so the line lands at one of the two places with that place's
parent: `two_placements_of_one_line_at_once_resolve_to_one_whole`
shows a map value resolving whole, on Loro 1.16.0. Written as two
attributes, a parent from one device could meet a rank from the other,
and a family whose members were each re-parented could split; the
third round held a family together only by every drag writing the same
keys in the same sequence. Do not split the placement into two marks,
and do not write the members of a moved family: **moving a family
writes its head's placement alone**, and the lines under it follow by
key. With equal histories two placements tie on the Lamport clock and
the higher peer wins
(`a_family_nested_on_one_device_and_dragged_flat_on_the_other_stays_whole`):
which device that is has nothing to do with which one was offline.

### The data nests deeper than the view

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/model.rs
    - core/crates/keepclone-document/src/editor/checklist.rs
```

**A family nested on a drop keeps its lines under its head**, since
only the head's placement is written, so the data can hold a line under
a nested line while the view shows one level. Anything that asks "which
lines are under this row" has to say which it means: `Body::children`
and `Body::carried` read the data, `Body::family` and
`ChecklistItem.parent` the view. **An operation on a nested row treats it
as one item** (D24, the maintainer): before a drag, a tick or untick, an
outdent (the backspace that outdents included) or the X acts on a nested
row that has lines under it in the data, `as_one_item` places those lines
under the row's own parent right after it, in their rendered order, in
the same commit. Without it, dragging the row would take rows the user
sees as its siblings along. An operation added later that acts on one
row has to call it.

### A checklist row is named by its line's key, never by its `\n`

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/model.rs
    - core/crates/keepclone-document/src/loro/body.rs
```

**`ChecklistItem.id` is what a shell keys a row's field by**, and the
line's index cannot be it: a line added or removed above moves every
index below, and a field handed to another row restarts the keyboard.
The id is `Order::key(line)`, else the key the line's `\n` mints
(`Document::newline_keys`), which is also what a later mint would
write, so a keyless line keeps its id when it is given its key.

```yaml
survives:  an edit above, a tick, a drag (a placement write), a return
           inside the row (the head keeps the key), a join onto it (the
           survivor takes the first line's attributes), the undo of a
           deletion (the key mark comes back with the text)
changes:   on a keyless line joined onto: the surviving \n is the lower
           line's, so the id is the one that \n mints
unique:    held keys first, unique by the shared-key read; the keyless
           lines after, in text order, each taking derived_key of its
           candidate until it is free. A line with no \n of its own
           starts from its index
same:      on every device holding the document: nothing in the rule
           reads which device asks
```

**Not the `\n`'s own Loro id**, which is what a first reading reaches
for: an undo re-creates a deleted `\n` under a new id, and a join keeps
the lower line's `\n`, so both would hand the row a new id exactly when
it should keep its old one. The key is a mark, and Loro's undo restores
marks with the text ("Loro's undo re-inserts deleted text under new
ids", above).

The keys the `\n`s mint are read in one pass over the body and carried
on `Note.newline_keys`; `Document::newline_key` per line would read the
body once per line. Reading the id writes nothing: no key is minted on
read and no keyless line repaired.

### Checkboxes

**Showing checkboxes is a register on the note (D5), and a tick moves
nothing (D6).** Every hard line is one item; a soft-wrapped line
belongs to its item. The checked section is a view over the order, so
an untick finds the line where it always was.

```yaml
show_checkboxes():         sets the register and, in the same commit,
                           gives every line the order reads no rank for a
                           key and a placement between its neighbours (so
                           a note that never showed them reads in text
                           order), and ties apart; no visible order
                           changes. A last line with no \n is given one
                           and is an item like the others. An empty body
                           writes the register alone
hide_checkboxes(delete_checked):
                           one commit: with delete_checked the ticked
                           lines go first; the lines out of the order are
                           cut and reinserted so the text reads in it
                           (the longest run already in order stays put);
                           every tick, key and placement is cleared, and
                           the register. Headings stay. Asking is the
                           shell's
set_checked(line, on):     only while shown. Nothing moves. A flat line
                           ticks or unticks its family with it; a nested
                           row only itself (D24), except that unticking
                           a nested row whose flat line is ticked unticks
                           that line too, in the same commit (D6)
untick_items_holding_unticked_rows():
                           unticks every ticked flat line with an unticked
                           row rendered under it; says whether it wrote;
                           does not commit. The session runs it (above)
checklist():               unticked lines, then ticked lines, each in the
                           order, each with its text index; a nested row
                           names the flat line of its family
uncheck_all():             unticks every line where it stands
delete_checked_items():    deletes every ticked line; an unticked line
                           placed under a ticked one (defensive: no
                           operation leaves one), takes the place of the
                           highest ticked line above it in the data,
                           under that line's parent (D23). May leave an
                           empty body
append_item():             "add item": only while shown. An empty,
                           unticked, flat line with a key, placed among
                           the flat lines after the family of the last
                           unticked line in the order (its ticked nested
                           lines included), and in the text right after
                           that line; on an empty body, the first item.
                           Caret at it
indent(line):              only while shown: a flat, unticked line whose
                           flat line above it in the order exists and is
                           unticked (4.3). One placement write: under
                           that line's key (written first if missing),
                           after what is placed there. Its own nested
                           lines keep naming it and render nested too.
                           The first item writes nothing
outdent(line):             only while shown: a nested, unticked row. Its
                           key if missing; its placement, flat, right
                           after its family's head; then each row below
                           it in that family not already following it,
                           placed under it. Nothing moves on screen (D23)
delete_line(line):         the X on an item (D17): a flat row and every
                           row rendered nested under it, ticked ones
                           included, in either mode, each its characters
                           and its own \n, in one commit, so one undo
                           brings all back with their placements (the
                           maintainer's rule, as Keep). A nested row goes
                           alone (D24). No other line's text or attribute
                           is written, except the lines the data keeps
                           under a nested row; the last item leaves an
                           empty body
```

**A ticked item holds only ticked nested items** (D6, the maintainer,
as Keep). Ticking a flat line ticks its family; unticking a nested row
whose flat line is ticked unticks that flat line as well, and no other
row, in one commit and so one undo step. The flat line is the one the
row renders under, never a line the data keeps it under (D24). The
converse does not hold: a flat line stays unticked when its last
unticked nested row is ticked.

**Two devices can break it without either writing it**: one ticks an
item while the other adds a row under it or unticks one. The session
mends it (the maintainer): right after every import, undo and redo,
while checkboxes show, `untick_items_holding_unticked_rows` unticks each
ticked flat line with an unticked row rendered under it, and nothing
else, and commits that with `commit_outside_undo`. The unticks follow
from the lines alone, so every device importing the same changes writes
the same ones, and equal writes of one attribute converge. The commit is
no undo step of the device that made it, as an import is not; an undo
of the device's own tick afterwards leaves no ticked item holding an
unticked row, and an undo that ticks an item again over a row added
since is mended the same way.

```text
phone: tick food          laptop: return after bread, "salt"
food    ✓                 food
  bread ✓                   bread
  cheese ✓                  salt
                            cheese
after both import:        food, salt unticked; bread, cheese ticked
```

**No local operation leaves that state.** A return or each line break
of a paste on a ticked item makes a ticked item (the maintainer, as
Keep; a paste is an intended difference, on
[`differences-from-keep.md`](../../../doc/differences-from-keep.md)), and
a selection deleted across items unticks an item the unreadable read put
an unticked row under, in the same commit. Indent, the drag, "add item",
the joins and outdent place an unticked row only under an unticked item.
A randomized run of every checklist operation found no break with these
in place, and breaks in return, paste and selection delete without
them. What remains is a document a session opened as it was written,
until its next import, undo or redo: `delete_checked_items` keeping an
unticked row under a ticked one (D23) is defensive code for that, not a
case a user reaches.

**The checked section shows context** (D18, 4.4). Before a ticked nested
row whose flat line is unticked, the checked section holds one row for
that flat line with `context: true`, once per run of such rows under it;
the flat line also stands in the unticked section. A ticked flat line
gets no context row. Where a context row is tapped is the shell's.

```text
food                     unchecked: food, salt, tent
  bread  ✓               checked:   (food)  context
  cheese ✓                            bread
  salt                                cheese
  oil    ✓                            oil
map      ✓                          map
  pins   ✓                            pins
tent
```

**An empty checklist is an empty body** (D12). Removing the last item
leaves no lines, the checklist has no items and nothing renders; the
shell offers "add item", which creates the first. With checkboxes hidden
the empty body is an empty note, and a character typed, a return or a
paste writes the first line's `\n` in the same commit.

**A ticked line is not draggable and cannot be outdented** while ticked.

### Showing checkboxes writes in one batch, in the per-line sequence

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/editor/checklist.rs
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/document.rs
```

**`show_checkboxes` hands every key and placement to one
`Document::write_line_attributes` call**, and `LoroDocument` makes the
batch in one read of the body. One `set_line_attribute` reads the whole
body twice (`writable_body`, then the scan for the line's `\n`) and a
`newline_key` once more, so the writes one by one cost a keyless line
five reads of the body: lines × characters, quadratic in the note.

```text
release, show_checkboxes_cost.rs, a keyless note of n lines x 80
characters, median of 5 (load average 1.5-1.6 on the shared host)

lines    one by one    one batch    faster
  250      32.8 ms       3.1 ms      10x
1,000     470.0 ms      13.2 ms      36x
2,000   1,832.8 ms      27.9 ms      66x
2,000 over 1,000:   3.9x one by one, 2.1x in one batch
```

**The batch keeps the sequence the writes had one by one**: per line
of a flat run its key (where it holds none) and then its placement, the
runs in order, then the nested runs. The same state written in another
order, keys first, is a different sequence of operations and so a
different delta for every other device. The trait's default makes the
calls one by one, and it is the reference the batch is held to:
`tests/show_checkboxes_in_one_pass.rs` runs the show through
`Recording`, which does not override the batch, and compares the two
deltas operation by operation (keyless, keyed and tied lines, a nested
run, a last line with no `\n`, non-ASCII text). A test double given an
override of its own would compare the batch with itself. Both sides
take their writes from the one list the show builds, so that list's
order is pinned apart, by the sequence `Recording` records on a body
with keyless flat lines either side of a nested run.

What holds the positions still across the batch: a mark moves no
character, and the one text write, the last line's missing `\n`, is
made by `writable_body` before the first mark, as the first
`set_line_attribute` would make it. An empty batch writes nothing, not
even that `\n`. Hiding checkboxes, Untick all, the paste and the
return batch their writes the same way (below).

### Hiding, unticking and the paste write in one batch too

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/editor/checklist.rs
    - core/crates/keepclone-document/src/editor/text.rs
    - core/crates/keepclone-document/src/editor/lines.rs
    - core/crates/keepclone-document/src/editor.rs
    - core/crates/keepclone-document/src/loro/document.rs
```

**Each decides its line-attribute writes from one read of the body and
hands them to one `write_line_attributes` call**, in the sequence the
writes would have line by line, reading the body again before each.
Line by line, each would read the whole note once or more per line it
changes: hiding a 1,000-line list would read it thousands of times.

```yaml
uncheck_all:        one read; Checked(false) per ticked line
hide_checkboxes:    the ticked lines deleted from one read (delete_lines,
                    last line first); move_into_order (below); one read,
                    then per line in text order the tick, key and
                    placement that differ from the default; then the
                    closing pass (below)
split_attributes:   one read after the insert (and one newline_keys for
                    the keys); per made line what give_attributes,
                    start_fresh and tick_like wrote one by one, then the
                    placements (Placement::writes)
the return:         at the end of an item, MintKey, its tick, its
                    placement, as one batch
give_attributes:    one read, its writes as a batch
```

**A decision from one read equals the re-reads only while no write
changes what another line reads.** On a body no race touched it never
does: a mark moves no character, and each line's mark covers its own
`\n` alone. After a return typed concurrently beside a line's `\n` it
does not either: the read gives the rest of a raced range to no `\n`
(the carrier section above). It still can in the case accepted there,
two anomalies at once: when the `\n` a raced range names was deleted
or restored by an undo, rewriting the line can hand its old value to
the other `\n`. Untick all and the paste take the risk the single
untick takes; hiding does not, since it promises that nothing of the
mode survives.

**So a hide ends with a closing pass**: it reads again and clears what
that read still finds, until a read finds nothing. On a body no race
touched, and after the three races below, the first read after the
batch finds nothing and nothing more is written: a hide that stops
after its batch passes the three race tests too. It ends because every
write gives one line's attribute a mark of its own, which that line
reads from then on; a pass more than there are line attributes is
refused as a defect.

**`move_into_order` reads the body once.** A whole line cut, or a line
inserted at a line's start, changes no other line's text, so each moved
line's content comes from that read and the positions are kept in step
with each cut and insert. At a line's start nothing is inherited, so
the insert reads no marks; a `\n` just inserted reads no attribute, so
only a moved line with a heading reads the body again, to write it.
`longest_ascending` is unchanged and quadratic, in integers only.

**`writable_body` reads the last character, not the body.** Every text
write goes through it; reading the whole body made each cut and insert
of a hide cost the note's length.

The sequence is held by `tests/hide_untick_paste_in_one_read.rs`. Each
scenario's file under `tests/hide_untick_paste_in_one_read/` is every
write the operation makes when it reads the body again before each
line, in order; a double that does not override the batch must make
exactly those writes, and `LoroDocument`'s own batch must make the same
operations (`operations_since`) and leave the same lines. A scenario
with no file writes one and fails. The scenarios: hide in
order, on keyless ties, on a last line with no `\n`, moving marked and
heading lines, moving a nested run, with delete; Untick all; a paste
above, inside and at the end of an item, among ties, in non-ASCII text
and into a plain note; a return at an item's end, inside, at its start
and in a plain note; and the other callers of the helpers changed (the
cross, Delete ticked items, `write_content`, both backspaces, a delete
across a line break, Add item). The same file counts the reads each
operation makes through the trait at 8 and at 32 lines, and runs a hide
after a return beside a ticked line in both peer orders and three
layouts: a return at the start of the next line, a return typed alone
at the end of the ticked line, and `\nnew` typed at its end in one
insert. Read "whatever its id", a write would reveal the tick on the
new line in the first two and on the ticked line itself in the third,
which a hide that re-reads before each line also misses, since the
line it clears comes after the one revealed. The read of the carrier
section reveals nothing in any of them, and the tests hold the hide to
its promise whatever the read.

```text
release, long_checklist_cost.rs, n lines x 80 characters, median of 5;
line by line at load 4-23, one batch at load 15-16 (a shared host)

                     line by line             one batch          2,000
arm                  1,000      2,000       1,000     2,000    / 1,000
hide, in order       5,628 ms  30,852 ms     89 ms    175 ms    2.0x
hide, reversed      34,564 ms 122,976 ms    318 ms  1,190 ms    3.7x
hide, with delete    8,532 ms  38,699 ms     71 ms    143 ms    2.0x
untick all             917 ms   3,913 ms     31 ms     64 ms    2.1x
paste, checklist     8,209 ms  29,284 ms    102 ms    290 ms    2.8x
paste, plain note      591 ms   2,404 ms    3.1 ms    6.1 ms    2.0x
```

**What still grows faster than the lines is Loro's, not the reads.**
Split at 1,000 and 2,000 lines (a timing double, run once): a hide
that moves every line spends 193 then 820 ms in Loro's `delete_text`
(1,999 calls at 2,000) and 97 then 396 ms in its one commit; the paste
spends 50 then 231 ms in its commit and 22 then 45 ms in the batch.
The editor's own work, `longest_ascending` and the positions included,
is 8 then 30 ms. A delete and a commit each cost more on a longer
note, so a hide that moves most lines of a long list costs more than
twice as much at twice the lines, and a paste of many lines about
three times.

### The same writes export the same bytes on one build target

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/body.rs
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/loro/operations.rs
```

**It holds only because every map value is put into Loro's map in a
fixed order.** A line attribute's value (`{value, line}`, and a
placement's `{parent, rank}`, `body.rs`) and a picture's value
(`{mime, width, height}`, `loro/document.rs`) are maps. Loro keeps a
map value's entries in its own hash map, which has no seed, and
encodes them in the order that map yields them; where two keys collide
in it, that is the order they went in. So `attribute_value` and
`attachment_value` collect their entries into `LoroMapValue` in one
fixed sequence. A std `HashMap` put back into either still compiles
and reads the same, but its seed differs from one map to the next: the
same writes then export a different delta, checkpoint and stored note
on every run, on Loro 1.16.0. The delta keeps its length; the
checkpoint and the stored note also change length, by a few bytes,
from one run to the next.
`tests/same_bytes.rs` fails on that. On 1.16.0 a placement's two keys
come out in one order whichever went in first; it is built in a fixed
order all the same, so the claim rests on no two keys' hashes.

"The same bytes" covers the plain delta, checkpoint and stored export,
for the same writes from the same state, on the same peer, at the same
commit stamps. Where it stops:

```yaml
another peer:         its id is in every change, so the bytes differ
another build target: Loro's map hashes a machine word (usize), so a
                      32-bit build (wasm32) may order a map's entries
                      differently from a 64-bit one
the sealed row:       sealed under a fresh content key every time, so
                      it differs by design (sync.md, "The sealed body")
```

Nothing reads the order: a device importing either export holds the
same value. A test that compares two paths on one peer may compare
their bytes. `LoroDocument::operations_since` spells each operation
with its maps' entries sorted, so a failing comparison names the
operation that differs, and it holds on any build target.

### The drag: `drag(line, gap)`

**A drag writes placements, never text** (D11). No move primitive exists
on the trait.

```text
the rows       the gap counts rows of the unchecked view, in the order:
               gap 0 above the first, gap n below the last
what moves     a flat line and every line placed under it, ticked ones
               included, by key; a nested row alone (D24)
own gaps       the gaps above, between and below the moved rows write
               nothing
level (4.2)    the line takes the level of the unticked row below the
               gap, flat at the end. So a family dropped right after a
               flat item with children, or between two nested items,
               comes out wholly nested; after the last nested item of the
               last family, or between two flat items, flat
a flat         among the flat lines, right after the family of the row
  landing      above, ticked members included, so nothing is taken from
               its parent
a nested       under the line the row below the gap is placed under,
  landing      right before that row among its siblings; that line's key
               written first where it has none
writes         for a nested row with lines under it, as_one_item first;
               the line's placement; then any re-ranking of tied
               neighbours. No text, and no member of a moved family
a ticked line  has no handle: writes nothing
a gap past n   NoSuchGap; while checkboxes are hidden, nothing
```

```text
rows before        drag "food" to gap 1       drag "food" to gap 5
tent               tent                       tent
  pegs               food     (nested)          pegs
food                 bread    (nested)        map
  bread              pegs                     food
map                map                          bread
```

The text is unchanged in both: `tent / pegs / food / bread / map`. In
the middle column the data keeps "bread" under "food", which is itself
under "tent"; dragging "food" again moves "food" alone, and "bread"
stays under "tent" where it rendered.

### Title, registers, sets

```yaml
title_insert(at, text):   "\r\n", "\n", "\r" each become a space: a
                          pasted paragraph reads as one line. Then cut
                          to the room below TITLE_LIMIT, 999 scalars,
                          Keep's limit: the tail is kept nowhere, and a
                          title with no room left writes nothing. What
                          goes in is `title_insertion`, the function a
                          shell asks before it draws. There is no mark
                          operation on the title
title_delete(range):      empty range writes nothing
                          nothing else cuts a title: not a read, a
                          merge, write_content or a copy. Two devices
                          typing up to the limit merge past it; that
                          title is kept whole, takes deletes, and takes
                          no insert until it is below the limit
write_field(write):       a value the note already reads as writes
                          nothing, compared as the field's typed value:
                          a flag never set reads false, so an unpin of a
                          note never pinned writes nothing, makes no
                          undo step and leaves the edited time; a colour
                          taken off twice is one edit
write_rank(rank):         a move, which is no edit (ADR-0039 r22): what
                          is pending is committed first, then the rank
                          alone in one commit outside undo, marked as a
                          change of place, which updated_at steps past
                          (D8); the rank held writes nothing. A note's
                          or a copy's first rank is a write_field inside
                          the change that makes it, an edit
add_label / remove_label: a member added, or a non-member removed,
                          writes nothing
remove_labels(ids):       remove_label per id; through a session one
                          undo step for all of them
strip_labels(ids):        every id the note carries taken off, not
                          committed; through a session one commit
                          outside undo, for a purge or the strip
                          after a pull (ADR-0018)
write_trash_stamp(stamp): sets the trash stamp, or takes it off for
                          None; the stamp held writes nothing; not
                          committed; through a session one commit
                          outside undo, for a Trash or Restore of an
                          open note (ADR-0013)
add_attachment(ref):      an identical reference writes nothing; the
                          same hash with other dimensions is a new add;
                          not committed; through a session one commit
                          outside undo (ADR-0014 §5)
remove_attachment(hash):  every add of that hash, not committed;
                          through a session one commit outside undo
                          (ADR-0014 §5)
```

### What the sync crate reads of a note, and writes on a copy

The sync crate names no field and no attachment entry
([ADR-0023](../../../doc/adr/0023-records-route-to-their-domain.md)'s
2026-10-09 entry). What it needs of a note is asked here:

```yaml
Document::attachment_hashes / Note::attachment_hashes:
                          every entry's hash, in attachment order, as
                          carried; whether one is an address is sync's
                          to judge, since an address is a blob's
Document::is_trashed:     it holds a trash stamp
Document::rank / Note::rank:
                          its Rank; a note without one is broken
Document::check:          every field keeps its rule (BrokenNote
                          otherwise); what sync asks of a pulled note
                          before it stores it, and holds it when not
Rank::before_all(ranks):  Rank::between(None, the lowest), "n" for none
mark_as_copy(document, origin, rank):
                          copy_of, copy_cause, then rank, set; one
                          commit
rewrite_attachments(document, readdress):
                          every entry removed, then each added back under
                          the hash readdress gives it, one commit each;
                          an entry it answers None for gets no add and no
                          commit
```

**The copy functions make plain trait calls, not the editor's.** The
editor skips a value already held and finishes an `Edit` for a shell;
a copy's change history is part of what it is, because an attachment
entry's place in the list is the order its tags were written in
(ADR-0034). So these make exactly the calls listed, in that order, and
decide nothing: when to fork, the cause, the rank above every note and
which pictures are sealed again stay in the sync crate's `fork.rs`.

### Anchors: a caret across an import

**A shell never keeps a raw offset across an import** (D14). It asks
the session for `anchor(at)`, imports, and turns it back with
`resolve(anchor)`: the anchor names a character, so the offset
follows it through whatever the other device inserted before it. It
names the character **before** the caret and resolves one past it, so
text another device inserts exactly at the caret lands after the
caret — `Wond|` stays `Wond|REMOTE`, and the word being typed keeps
its suggestions. On a line's start (the body's start, and its end
while the body ends in a `\n`) it names the character **after** the
caret instead, as the trap below says. A deleted character resolves to where it was deleted
from, with nothing added. An anchor from another text is
`MalformedAnchor`. It is Loro's cursor, encoded; F099 and F100 are its
readers.

```yaml
# caret |, the other device inserting at the caret's offset
line end   Wond| + REMOTE      ->  Wond|REMOTE
mid-word   Wo|nd + X           ->  Wo|Xnd
line start milk\n|tea + REMOTE ->  milk\nREMOTE|tea
row start  a return on the item above, its \n written after the
           item's own, at the caret -> the caret stays on its row
both typed this device's er and the other's XY at one offset ->
           the caret right after er, in either merge order
```

The application's `HoldCaret` ties the same way through the view log,
and so does a character typed against an older view: either maps to
before an insert at it, except where that is a line's start, so the
character lands where the caret is drawn. A return maps to after it
(`application-api.md`).

#### An anchor names the character on the caret's side of its line

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-core/src/application/editor.rs
```

**Loro ignores a cursor's side for a live character**: `get_cursor_pos`
resolves the id to that character's index whatever `Side` it carries
(`loro-internal` 1.16, `DocState::get_relative_position`); the side
matters only for a cursor with no id, on an empty body. A caret biased
backward cannot be asked of Loro, so the bias is *which* character is
named: the one before the caret, with `Side::Right` as this
document's own mark that `resolve` adds one — after converting the
event index back, and only when Loro answered no `update`, which it
answers for a character it traced back through a delete.

**On a line's start the character before is the wrong one.** A return
at the end of a checklist item writes its new `\n` after the item's
own — exactly at the next row's start. A caret there, above all on an
empty row a return just made, would follow the `\n` before it into the
other device's new row and take the focus with it. So a line's start
names the character after the caret, as a plain cursor would; its cost
is that a remote insert at the very start of the caret's line lands
before the caret (`REMOTE|tea`), and a caret on an empty row follows
it. Anything that holds a caret or places a typed insertion by offset
against an older view has to decide the same way against the document,
not against that view.

## Undo

**Loro's `UndoManager`, local-only** (ADR-0039 r9): it reverts this
device's steps and never what an import brought. Its own merge interval
stays 0; steps are grouped by the session.

**Typing is grouped into steps** (D13, ADR-0039 r16). A character edit
(`insert_text`, `delete_text`, a backspace that deletes a character)
opens an undo group, or extends the open one, and the step ends:

```yaml
- when TYPING_STEP_MILLISECONDS (1000) have passed since the step's
  FIRST edit, at the next character edit
- at any operation that is not a character edit: a mark, a tick, a
  return, a heading, a register
- at caret_moved(), undo and redo; a toggle under the caret does not
  end it, since it writes nothing
- before an automatic edit, which is a step of its own
- at an import that changes the lines; a remote pin leaves the step
```

The time comes from a `Clock` the session is given, so tests move it by
hand; there is no default clock, because `std::time` panics on
`wasm32-unknown-unknown`.

```text
"* milk", typed          three steps: "* ", the bullet, "milk"
"abcd" at 250 ms each,   two steps: "abcd", "ef" (the step ends a
  then "ef"              full second after "a")
typing, bold, typing     three steps
```

### Loro's undo merge interval folds whatever lands inside it

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/session.rs
    - core/crates/keepclone-document/src/loro/document.rs
```

`UndoManager::set_merge_interval(ms)` looks like typing groups for
free, and is not. A local commit within the interval of the current
step's *first* commit merges into that step, whatever it is: an
automatic marker edit typed within a second of the text before it
would fold into the typing, and the backspace that takes the automatic
edit back would take the typing too. `record_new_checkpoint` does not
split a step inside the interval. So the interval stays 0 and the
session groups explicitly.

### An undo group ends on an import, and cannot be opened twice

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/session.rs
    - core/crates/keepclone-document/src/loro/document.rs
```

`group_start` while a group is open fails (`UndoGroupAlreadyStarted`),
so `begin_undo_group` ends any open group first. An import that
touches a container the group touched ends the group inside Loro; with
one body text, any remote body edit ends a typing step. The session
tracks that by comparing the lines before and after an import and
ending its own step when they differ, so its idea of an open step never
outlives Loro's.

### A write the session makes on its own has to be kept out of undo

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/session.rs
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-core/src/account/labels.rs
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-core/src/account/attachments.rs
    - core/crates/keepclone-document/src/account/labels.rs
```

Every local commit is an undo step to Loro's `UndoManager`, including
the untick the session writes after an import. Recorded, it becomes the
device's newest step: the user's next undo takes back the untick and
ticks the item over its unticked row again, and the step the user meant
needs a second undo. `commit_outside_undo` commits with an origin the
manager is told to exclude (`add_exclude_origin_prefix`), and Loro then
composes the change into both stacks the way it does an import, without
clearing redo. The exclusion is registered on the manager, and
`undo_manager` in `loro/document.rs` is the one place a manager is ever
built, so nothing can hold one that has not registered it. Pending
writes of an operation must be committed before the repair writes, or
the origin
takes them out of undo too: every path into the repair (import, undo,
redo) commits first.

A purge is the second such write. The label went from the labels
screen, not from this note's editor (ADR-0039 r9: undo is about the
person's edits to the note), so `Session::strip_labels` takes its ids
off an open note in one commit outside undo. Recorded instead, the
next undo would put back ids that resolve to nothing — a press that
shows no change and writes the ids back onto the note on every device,
undoing ADR-0018's strip. It commits first, as the repair does, and
leaves the typing step open. Measured on Loro 1.16: a commit outside
undo inside an open group folds into no step and does not close the
group, but the typing before it and after it undo as two steps. A
strip that takes nothing off writes nothing, so it splits nothing.

The trash stamp is the third. Trash and Restore move a note and are
not edits of it — Keep's undo never trashes or restores — so
`Session::write_trash_stamp` writes the stamp on an open note in one
commit outside undo, the strip's shape, and `NoteWrite::on_session`
routes `FieldWrite::TrashedAt` there whichever command sent it.
Recorded instead, a Restore would be the next undo and put the note
back in the trash, and a Trash would be a step no press reaches while
the note is trashed (Undo there is refused) and the first one reached
after a restore. The steps on both stacks stay, so the next undo after
a restore takes the edit made before the trash, and an older step on
another field (a pin) undoes without touching the stamp. A move's
rank is kept out alike: `Session::write_rank` writes it in one commit
outside undo, the strip's shape, because a change of place is not an
edit (ADR-0039 r22). Recorded instead, the Undo of a note open during
a drop would put its card back where it was dropped from. Every
other field written through a session stays an undo step.

A picture's attach and its removal are the fourth, and the ones the
person makes: a picture's entry and its bytes are kept together by
the write that changes the entry, and an undo is no such write.
`Account::remove_attachment` queues the blob's delete in the same
write, so `Session::remove_attachment` takes the entry off in one
commit outside undo (ADR-0014 §5, and Keep offers no undo there
either). Recorded instead, an undo would put the entry back while its
delete is still sent: this device keeps its bytes and draws it, every
other one answers `BlobDeleted`. `Account::attach_picture` stores the
sealed bytes with the entry, and until the transfer pass uploads them
they are the only copy; so `Session::add_attachment` puts the entry
on in one commit outside undo too. Recorded instead, an undo would
take the entry off with no delete owed: the next transfer pass frees
what no note names (`free_unnamed`), so a pending picture's bytes are
gone and a redo names an address with no bytes anywhere, and an
uploaded one stays on the account with nothing to delete it. A wrong
picture is taken off from the viewer, which owes the delete. Unlike
the three above both end the typing step and forget the pending
toggle, as any operation does, and commit pending writes first. The
steps on both stacks stay, so neither costs the person an earlier
undo or a redo they had, unless the store refuses the write of one
that changed the note: the session is then put back, with both stacks
empty (*A put-back reuses the ids of the changes it drops*, below).
Loro transforms an undo over an excluded commit with the undo's side
prior (`left_prior` in loro-internal 1.16's `undo.rs`), so an older
step on a map key the excluded commit also wrote keeps that commit's
value: its undo writes the value again and shows nothing. Such a step
is spent, and the press skips it (*Loro's undo answers done for a
step that changes nothing*, below).

The copy review's keep is the fifth. `Session::write_content` makes an
open note read as the copy it was forked into (`editor::write_content`,
a line diff over the primitives: shared lines keep their `\n` and take
the copy's marks and attributes, the rest are rewritten), and every
commit it makes is outside undo. The write is made on the review, not
in the note's editor, and its pictures cannot be an undo step
(`B101`): the note's own are deleted with it and the copy's come off
the copy, so a step that undid the text and not the pictures would
leave the note reading as neither version. It ends the typing step and
forgets the pending toggle, as the removal does, because the text they
stood in is gone, and commits pending writes first. The steps on both
stacks stay, taken over it: an undo of a step whose text the write
replaced finds nothing left to take back, and never brings the older
content back.

The strip keeps undo from bringing a purged id back, but not a step
the person made before the purge that holds one: taking the label off
the note, or adding it and undoing that. Loro restores such a step as
it was, and can neither drop one step nor filter what it restores. So
for every undo and redo `Account::edit_note` asks the labels record
which ids end at a purge — own entry or alias chain
(`Labels::purged_among`) — and hands them to
`Session::undo_keeping_off` / `redo_keeping_off`, which strips those
the note carries after every step, outside undo and in the same write.
The record is read before the rewind: a read that fails refuses the
press with the session unmoved, where one failing after it would leave
the undo done, the press refused, and the restored id written by the
next edit. A step that held only such ids is spent, and the same press
takes the step below. The strip is keyed on `purged`, not on resolving
to nothing: an id this device does not know may be a label another
device made that has not been pulled yet, and it stays.

### Loro's undo answers done for a step that changes nothing

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/session.rs
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-core/src/account/notes.rs
```

`UndoManager::undo` answers `true`, and pushes a redo item, for any
step that wrote an op — and Loro's own loop past an empty step only
skips one that writes none. A map delete of a key that is already gone
is an op: the transform over a later write keeps it under
`left_prior = true` (loro-internal 1.16 `undo.rs` `fn undo`,
`MapDelta::transform`). So a step is *spent* when everything it wrote
was taken over since — another device cleared the register the step
set, the session's strip took off the label the step put on, a step
restored a purged id that the account strips again — and undoing it
answers done, writes, and shows nothing. Neither the version nor the
frontiers can tell: both move on a spent step.

So one press in `Session` is a loop: step, keep ticked items whole,
strip the ids the caller keeps off, and compare the note with the
note before the press, `updated_at` left out because every step
stamps one. It stops at the first step that changed the note, when
Loro answers it took no step, or when the stack is empty, and answers
whether the note changed. A test clock that never moves would hide a
comparison that kept `updated_at`; the tests stamp the press later
than the steps.

```yaml
what the loop does not undo:   a skipped step's write stays in the
                               document and syncs, in the same write as
                               the step below: Loro cannot drop a
                               committed change
a spent step at a stack's end: one press, answering unchanged, and the
                               button greys: knowing a step is spent
                               takes running it
the redo stack after a skip:   the skipped step's redo item sits below
                               the real one, so the last Redo can be
                               such a press
the armed backspace:           one document.undo(), never the loop: it
                               takes back exactly the automatic edit
```

### A purge strips only the keys its device has seen

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account.rs
    - core/crates/keepclone-core/src/account/labels.rs
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-sync/src/pass.rs
```

A purge takes a label off a note by deleting the tagged keys the
purging device holds (the observed-remove set above). A device that has
not pulled the purge can still write one: `AddLabel` from a label sheet
drawn before it, or an undo that restores a key. That key carries a tag
the purge never saw, survives the merge, and nothing in the purge takes
it off — the note carries an id resolving to nothing, on every device,
for good. Keep never puts a deleted label back on a note.

So the account strips again after every engine run — pass, bootstrap
and lifecycle flush, whatever the engine answered — right after
`refresh_open_notes`, on whichever device holds both the purge and the
key: every id a note carries whose own entry or alias chain ends at a
purge (`Labels::purged_among`) comes off, a stored note in one engine
write, an open one through `Session::strip_labels` outside undo and
marked for its editor. A note with nothing to strip is not written, so
two devices that stripped the same key send nothing more once they have
exchanged the deletes.

**Which notes it reads follows from what the pull did**, so a pass that
brought nothing purged decodes no note beyond what it received:

```yaml
a pull that purged an id not purged before:  every note — any may
                                             carry a key of it
otherwise:                                   the notes the pull brought
                                             (the engine's received set)
no purge in the labels record:               no note
purged set unreadable before the run:        every note
known limit:                                 a row the quarantine held
                                             and `retry_quarantine`
                                             imports later is in no
                                             received set, so a key it
                                             carries is stripped only by
                                             a later pull of that note
```

`Account::notes_read_after_pulls` counts what the strip has read, which
is how the scope is pinned: a pass that brings one note of two reads
one, and the pass after it, bringing nothing, reads none.

A purge is compared as the set of ids ending at one, read before the
engine runs and after, so an alias write that lands a chain on an
existing purge counts as a purge arriving: the laptop aliased X into S,
the phone purged S before that write reached it, and every note
carrying X is swept when it does.

A strip that fails, or a kill between the pull and the strip, is not
redone for a note the next pull does not bring: the purge is then one
there was. The device the key came from strips it when the purge
reaches it, and the device holding the purge strips the note whenever
a pull brings it, so the key stays only where every device holding both
missed its strip.

The add paths do the rest: `set_note_label` and `AddLabel` through
`edit_note` write nothing for an id this device knows ends at a purge,
since a key written here is on no note a pull here brings.

### An undo stack may not outlive the history it stands on

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-sync/src/compact.rs
    - core/crates/keepclone-core/src/account/notes.rs
```

`UndoManager::new` reads where this peer's history stands and undoes
back to that mark. Over a blank document the mark is counter 0, so the
first local edit after an import is recorded as a step reaching back
over everything imported. When the import was a checkpoint, the
changes before its cut are not in the document: `split_span_based_on_deps`
unwraps a DAG node that is not there (`oplog.rs:806` in loro 1.16.0)
and the process **aborts** — not a `Result`, not a catchable panic, and
a destructor panicking during the unwind makes it non-unwinding. Only a
body carrying marks reaches it; a plain-text note undoes across the cut
without complaint, which is why a checklist is what any test of this
has to build.

So the stack is put over the document only once its history is there:
`opened_over` imports first and installs the manager after, and every
path that truncates history — `from_checkpoint`, `from_local` and the
reopen `compact_to` does — goes through it. `for_editing`, which takes a
row in by two imports when it is compacted, installs its manager after
the second (`tests/reopened_for_editing.rs`, a checklist undone after a
reopen). A device therefore holds an undo stack no deeper than the
document it is looking at.

Nothing a user can see is dropped by this. Undo belongs to an editing
session, as it does in Keep, where reopening a note offers nothing to
undo; and `compact_idle_notes` skips every record a shell has opened
(`SyncEngine::open`), so a note is compacted only between sessions.

**A pass sealing an open note is not a compaction, and does not reach
this.** Every pass now brings the records a shell holds open due and
seals them, so a note somebody is writing reaches their other devices
without being closed (`application-api.md`). A seal builds a *separate*
document from the stored record and exports a checkpoint or a delta from
it; it writes the stored record back only when that record owes a cut,
and it never opens the shell's `Session`. So the undo stack and the
anchors a session holds are structurally out of a seal's way, where a
compaction's reopen is exactly what they are not. Keep the two apart:
`compact_idle_notes` goes on skipping `open_records`.

**What else undo does:**

- **A remote edit in between survives** an undo and the redo after it;
  undoing a typing step leaves the characters the other device typed
  inside it.
- **Undone line edits restore their attributes on both devices.** An
  undone join, deletion across lines, drag of a family, drag of a
  nested line, nesting drop, family indent, outdent, the X and hide each
  bring back every line's heading, tick, key and placement, and the
  other device reads the same after importing
  the undo and the redo (`tests/undo.rs`, both peer orders). The hide's
  undo re-inserts the lines it moved under new ids; the carrier's
  one-`\n` rule is what gives them their attributes back (plan risk R4).
- **Redo is there only directly after an undo**; any new operation
  clears it.
- **Undo lives for the session.** A document opened over imported bytes
  or from a checkpoint has nothing to undo, and neither has a new note.
- **Loro skips steps that changed nothing** when a real step lies below
  them; `undo()` returns `false` only when none does.

## What two devices converge to

Each claim is a test in `tests/convergence.rs`, `tests/document.rs` or
`tests/undo.rs`, run on both peer orders of a tie and both arrival
orders of the deltas.

```yaml
pin on one while typing on the other:     both survive
lines added on one, a line edited on the
  other:                                  merged
the same line typed on both:              both insertions, one order on
                                          both; which comes first
                                          follows the peer ids
one types, the other imports each delta:  live; the watcher's undo stack
                                          stays its own
a line joined away on one, typed into on
  the other (the maintainer's Keep
  experiment):                            "line1\nline2\nline3" gives
                                          "Aliane1aBxb\nClicne3c" on
                                          both: every typed character
                                          kept, where line 2 was
a join on one, typing into both lines on
  the other:                              every character; the first
                                          line's heading
a tick on one, typing at both ends of the
  line on the other:                      both; checked; nothing moved
an item ticked on one, a row added under
  it or a nested row unticked on the
  other:                                  the item unticked on both, by
                                          each device's own repair; the
                                          other rows as each wrote them
the same item dragged to two places:      once, at one of the two places,
                                          the same on both; a family of
                                          three lands whole, also when the
                                          two devices' histories differ in
                                          length
Bug 6, a line added under an item's
  nested lines while the item is dragged
  elsewhere:                              the line follows the item:
                                          line1, line3, line2, 2.1, 2.2,
                                          a, 2.3 on both
a family nested on a drop on one, dragged
  flat on the other:                      whole, at one of the two places
                                          by Loro's order (higher peer on
                                          equal histories)
a family indented on one, dragged on the
  other:                                  whole, at one of the two places
a nested row dragged alone on one, its
  family's head dragged on the other:     both stand, every line once
checkboxes shown on both offline, then an
  indent on each:                         both indents stand (equal keys)
the X on an item, a line added under it
  on the other:                           the added line once, by the
                                          unreadable read
two returns inside one item on both:      every line once, by the
                                          shared-key read
an edit to an item dragged on the other
  device, either way round:               the edit is in the item at its
                                          new place
a drag on one, then hide on the other:    both hold the text in the
                                          dragged order
two returns on one item on both:          one total order; the next line
                                          placed between the tied lines
                                          re-ranks them apart
the only item removed on one, typed into
  on the other:                           the typed characters, as one
                                          line without attributes
the X on one, a tick of the line above
  on the other:                           the tick stands
typing into an empty body on both:        a line each
a tick of the JOINED line against a join: the tick stands on the
                                          survivor, with the first
                                          line's heading
two attributes of one line, one device
  each:                                   both stand
one attribute written on both:            one value on both
text typed beside a \n concurrently with
  its mark:                               stays plain (the carrier)
labels and attachments:                   add-wins in all four cases:
                                          add vs remove, remove after an
                                          observed add, two removes, a
                                          remove and re-add vs a remove;
                                          added on both is one member
```

### Accepted anomalies

What one text without line identity does under concurrency, and what
was accepted rather than built around. Every one converges; the devices
agree on the result, which is not the one either user intended.

```yaml
an edit concurrent to a hide:
  what:  the hide cuts and reinserts the lines out of order; characters
         the other device typed into a moved line stay where it was
  who:   the maintainer (ADR-0039 r17)
an edit concurrent to a D15 cut:
  what:  the cut lands; the typed characters stay where the line was
  who:   the maintainer (2026-09-17 review)
a first line typed into an empty body on both devices:
  what:  each device writes a \n of its own, so the two first lines
         stay two lines, in peer order
  who:   follows from the empty body (D12); not asked
Keep's dropped "x":
  what:  an insert inside a range the other device deleted survives
         here ("Aliane1aBxb") where Keep drops it ("Aliane1aBb");
         dropping it needs each character's insertion origin, which
         Loro does not expose (one-text.md)
  who:   the maintainer, accepted for now
a tick of the UPPER line against a join:
  what:  the join deletes the first line's \n, which is the one the
         tick marked, so the tick is lost on both: "milk" ticked while
         "eggs" is joined onto it gives an unticked "milkeggs"
  who:   the maintainer (2026-09-17 review)
which of two concurrent placements of one family wins:
  what:  Loro's order (Lamport clock, then peer id) picks one whole
         placement; Keep let the device that was offline win
  who:   the orchestrator, from the maintainer's check on Keep
         (2026-09-17); listed in doc/differences-from-keep.md
a return typed at the seam of a concurrently undone join:
  what:  the undo restores both lines, and the new line may read the
         default for a key the undo re-wrote, differently by peer
         order (trap above)
  who:   the maintainer (2026-09-17 review); no fix found inside
         Loro's delta
a whole line deleted on one while typed into on the other:
  what:  the typed characters stay, joined to the line that followed
  who:   the maintainer (D7), the same character-level rule as r11
```

## The sync surface

The crate hands out bytes and takes bytes. It knows no envelope, kind,
padding or record id; ADR-0040's sync is the caller's. `SyncSurface` is
the same surface as a trait of its own, implemented for every `Document`
and for `MapRecord`, which is what the sync crate names.

```yaml
version() -> bytes:          the oplog version vector, encoded; moves with
                             a local commit and an applied import, not
                             with a pending one
export_delta(since) -> bytes: every change since that version (Loro
                             updates); an unchanged document's is ~22
                             bytes and imports as nothing;
                             MalformedVersion for bytes that are no version
export_checkpoint_at(horizon) -> bytes:
                             a note: a shallow snapshot cut at the newest
                             causally closed set of changes older than
                             `horizon` (Unix seconds), so it holds the
                             state and the history since the cut; with no
                             such change, every change it holds. A
                             MapRecord: its snapshot back to its own root,
                             whatever the horizon
export_checkpoint() -> bytes: a shallow snapshot at the oplog frontier
cut() -> bytes:              a MapRecord replaces itself by a shallow
                             snapshot at its own frontier and answers the
                             same bytes: the row and the stored document
                             are the one cut. Only an account record cuts
rebuild(&cut) -> Rebuild {record, replayed, started_from}:
                             a blank MapRecord on the record's own peer,
                             with `cut` imported, plus the key and this
                             device's value for every key whose changes
                             the cut does not hold, and for each the
                             value this device held at the newest version
                             it shares with the cut (None where it held
                             none). A view's `replay` writes those back
                             under its own rules; the labels' view merges
                             a label's name and state from the three
compact_to(horizon):         a note replaces itself by its checkpoint at
                             `horizon`: same peer, text and attributes
                             kept, undo emptied. Nothing on a MapRecord
export_local() / from_local: what a device stores: Loro's full snapshot,
                             every change the document holds (a compacted
                             note's own shallow root included). from_local
                             is a reader's decode, cheap to open and not
                             to type into
for_editing() (LoroDocument, inherent):
                             the same note, version and shallow root, its
                             changes taken in as updates the way typing
                             leaves them; what a session and the copy the
                             store merges keystrokes into are opened as
                             (the trap below)
from_checkpoint(bytes):      a blank document on the peer the caller
                             passes, the bytes imported, nothing to undo;
                             MalformedBytes for anything else
import(bytes) -> ImportOutcome {applied, pending}:
  bytes already held:        applied false, pending false
  a delta ahead of its predecessor:
                             pending true, applied false, version()
                             unchanged; the predecessor's import into
                             the same document applies both. A local
                             export leaves it out, so a caller that
                             stores the document keeps the bytes (the
                             trap below)
  a delta of which only part has its predecessors here:
                             applied true, pending true; version() and a
                             local export hold the part that applied, and
                             the rest waits as above
  a delta older than the checkpoint this document was opened from:
                             Err(BehindCheckpoint), nothing applied
  a checkpoint cut after history this document does not hold:
                             Err(BehindCut), nothing applied
  a checkpoint of a map record cut anywhere but where this record's own
  history starts:            Err(BehindCut), nothing applied — the signal
                             to rebuild. A blank map record opens from any
                             checkpoint
  anything unreadable:       Err(MalformedBytes), nothing applied
stamp_commits_at(at):        the Unix seconds every following commit
                             carries, an undo's and an export's implicit
                             one included; `Session` passes it through
```

`pending` is what tells "waiting for a dependency" from "applied"
(ADR-0040 r7). A line's attributes survive a checkpoint round trip
(`a_line_attribute_survives_a_checkpoint_round_trip`).

**The cut, found** (`src/loro/horizon.rs`): per peer, the run of changes
stamped before the horizon, from the document's own shallow root; then
shrunk until every included change's dependencies are included, since
bytes from a peer are checked rather than trusted. Then a change of
place at the cut's frontier (`Document::write_rank`) is left out, and
the closure checked again, until the frontier holds none: the
checkpoint's root is an edit, so a cut note reads the edited time it
read before the cut (D8). That keeps rank writes, and no note content,
longer than the horizon asks: a note only ever moved since its last
edit keeps every move made since that edit, however old, so what it
keeps is bounded by the number of moves, not by time. Loro reduces the
frontiers to a common ancestor, so the cut can sit further back than
the horizon, never nearer. On the state-size example's note (40 lines, 63 KB of
history) the walk and export take under a millisecond in a release
build.

### A change's timestamp is also where the horizon cuts

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/loro/horizon.rs
    - core/crates/keepclone-core/src/account/notes.rs
```

A move must leave the edited time alone (ADR-0039 r22), and the
shortest way there looks like stamping the move's commit with the
note's older time. It breaks the checkpoint: `cut_before` keeps the
history back to the changes stamped before the horizon, so a move
stamped with a time older than the horizon falls behind the cut the
moment it is made. A device that synced before the drag then holds a
delta the checkpoint refuses, and gets its offline edit back as a
conflict copy, where ADR-0040 promises that only a device behind the
horizon forks.

So every commit keeps the caller's clock, a move included. The move is
marked instead: its one change carries the commit message
`keepclone:placement`, and `updated_at` steps past such changes to the
newest change that is not one (D8). The mark is a message and not a
container of its own because a message survives a checkpoint, its
re-export and an updates import, and Loro keeps it on a checkpoint's
root change, where a root change's containers shrink to its last
operation's. The cut leaves a move at its frontier out (above), so the
walk never has to stop on one.

### A local export leaves out an import still waiting

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-sync/src/apply.rs
```

A pending import waits inside the document that took it, and only
there. `export_local` is Loro's snapshot (`ExportMode::Snapshot`), which
encodes applied changes; the parked ones are not in it, and Loro offers
no export of them. A document reopened from the row and handed the
predecessor applies the predecessor and lacks the waiting change, where
the same document kept in memory applies both
(`a_local_export_leaves_out_an_import_still_waiting`).

A blank document that took one is worse off: its version is empty but
its arena is not, so a checkpoint imported after it is parked beside it
(`a_checkpoint_after_a_waiting_delta_in_the_same_blank_document_parks`),
and the residue survives a round trip through the row.

So whoever stores a document keeps a waiting import's bytes beside it
and imports them again once the predecessor has applied, and never
stores a document that took nothing: the sync layer's waiting rows
(`sync.md`, "A row waiting on its history is kept beside the document,
never in it").

### A note reopened for editing takes its history in as updates

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-sync/src/records.rs
```

**How a document got its history decides what typing into it costs,
not how much history it holds.** Every delta a Loro document imports
becomes a piece of body text of its own that Loro does not merge with
its neighbours, whatever the document holds already; a snapshot
encodes the pieces, and a document decoded from it (`from_local`,
`from_checkpoint`) holds them all again. A document that typed its
text, or took its whole history in as one import of updates, holds a
run of characters as one piece. Read against loro 1.16.0 with
`LoroText::iter`, one call per piece (`body_pieces`).

The store merges each keystroke into a copy of the row, one import a
keystroke (`sync.md`, "An open record's document is kept decoded
between keystrokes"), so the copy grows a piece per keystroke in any
form, and the row it writes encodes them all. A session decoded from
that row inherits them: after 1,600 keystrokes typed in four sessions,
1,611 pieces where the same history typed in one session holds 12.
Every edit reads the whole body (`writable_body`) and every read walks
it (`to_delta`, the newline keys), so each piece costs:

```text
release, the 200-line note of keystroke_over_a_session.rs on Loro,
reopened every 400 keystrokes; growth in µs per keystroke held
                        decoded (from_local)   for editing
session's edit          0.30                   0.00
lines (to_delta)        0.09                   0.00
newline keys            0.03                   0.00
the change blocks (export_delta) and the DAG (updated_at): flat in both
```

So the two documents typing goes into are opened with
`LoroDocument::for_editing`: the session (`Account::open_session`, which
`open_note` and a fork's reset both take) and the store's copy of a
record a shell holds open (`merge_edit`, through `Kept::held_as`, once
the merge applied something). It decodes the row as a reader does,
exports every change as updates and imports them into a blank document
on the same peer, and installs the undo stack after that. The session
then stays at a few pieces, since it types; the copy still grows one a
keystroke, but from few at each open, so the row carries the pieces of
the current session and not those of every session before it. The
row, its format and its history to the
horizon are unchanged, and every other reader (a pass, a seal, a fork,
a compaction, a fetch, the picture walks) keeps `from_local`: it reads
once and throws the document away. A watch on the decoded document is
taken off before anything moves it and put on the one answered, so the
open reports no change.

**A compacted row takes two imports.** Its updates depend on its
shallow root, so they are imported over the row's state at that root
(`ExportMode::state_only(root)`); imported alone, Loro parks them as
pending and `for_editing` refuses rather than open an empty note. The
root, the value, the version and `updated_at` are the row's, and a
delta from inside the horizon still merges while one from behind the
root is still `BehindCheckpoint` (`tests/reopened_for_editing.rs`).
The decoded document is checked out to its root before that export:
the export checks out to the root and back by itself, each way walking
every change since the root, 5.5 ms at 1,200 keystrokes held against
1.7 ms for the checkout first.

**Not a session cut at the frontier.** A shallow session opens fastest
and refuses every delta written against a version older than the
reopen (the trap below): a second device editing the same note
concurrently would reset the editor
(`a_reopened_note_merges_an_edit_written_before_the_reopen`).

What opening costs is one decode, one export and one import of what
the row holds, linear in the changes kept; with the rows the editing
copy writes, the reopen at 1,200 keystrokes held takes 1.5 ms where the
fragmented row took 2.3 ms (`keystroke_over_a_session.rs`,
`where_a_reopened_session_spends_a_keystroke`).

### A put-back reuses the ids of the changes it drops

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/document.rs
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/session.rs
    - core/crates/keepclone-core/src/account/attachments.rs
```

**`Document::put_back_to` is only for changes no store took.** It
rebuilds the document at an earlier version it holds, the way
`for_editing` reopens a note (above): a compacted note's state at its
root, then its changes up to that version as updates, sliced where the
version ends inside a change (`ExportMode::updates_in_range`), then a
new undo stack. The changes past the version are gone, and this
device's peer counts on from where the version stands, so the next
change takes the dropped changes' ids with other content. Loro names a
change by its peer and counter alone: a document that already holds a
dropped change keeps it, the new change under the same ids does not
replace it, and the two documents read differently for good.

So the one caller is a picture's attach or removal whose store write
was refused (`Session::add_attachment_storing` and
`remove_attachment_storing`; [`application-api.md`](application-api.md),
"A refused write leaves the open note ahead of its row"). Nothing
outside the session held that change: the write that carried it rolled
back whole, in one storage transaction; the engine's kept copy is used
only where the row is byte for byte what it was decoded from, and the
row is as it was; and a picture's change moves no text, so no view
counted it. A put-back after a write that stored part of a change, or
after a delta of it went out, is the divergence above.

```yaml
the undo and redo stacks:  empty. A stack belongs to the document it
                           was made over, and is installed after the
                           imports, never before ("An undo stack may
                           not outlive the history it stands on")
a watch:                   taken off before the checkout to a compacted
                           note's root, and put on the new document, so
                           it reports nothing of the put-back
the stamp, the counter:    carried over (handed_to)
a refused put-back:        a version the document does not hold whole
                           (ahead of it, or behind a compacted note's
                           root) is refused before anything moves; a
                           rebuild that fails checks the document back
                           out to its latest version and puts the watch
                           back
an import still waiting:   dropped, as by for_editing. A session holds
                           none: its imports are deltas from the stored
                           row against the session's own version, which
                           carry what they build on
```

### A document opened from a checkpoint refuses a delta from before it

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/document.rs
```

A shallow checkpoint holds no history behind its cut, so a device that
opens one cannot merge a delta written against an older version — an
offline device's push arriving after the checkpoint: Loro refuses it
(`ImportUpdatesThatDependsOnOutdatedVersion`), the crate reports
`BehindCheckpoint`, and nothing is applied. A device that holds the
history merges the same delta. Retrying never helps. This is why a note
checkpoint is cut at the horizon and not at the frontier: a straggler
from inside ninety days still merges into it
(`a_horizon_checkpoint_merges_a_delta_written_inside_the_horizon`),
and only a device behind the horizon is refused — which is the sync
layer's fork, on the writer's own device (`sync.md`).

### Loro parks a checkpoint cut after missing history as pending

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-document/src/loro/horizon.rs
```

Importing a shallow snapshot whose cut lies after history this document
does not hold does not fail in Loro: it answers `Ok` with the import
pending, the snapshot's changes parked inside the document waiting for
dependencies no row will ever bring. `LoroDocument::import` therefore
asks `horizon::reaches_cut` first. A blank document passes before
anything of the blob is read (the trap below); a document holding
history reads the blob's metadata (`LoroDoc::decode_import_blob_meta`),
and a shallow snapshot whose start frontiers this document's version
does not include is refused as `BehindCut` with nothing applied. A
delta and a full snapshot pass through. A device holding the history
imports the same checkpoint
(`full_history_imports_a_checkpoint_cut_at_the_horizon`).

### Loro's blob metadata is a decode of the blob

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/horizon.rs
    - core/crates/keepclone-document/src/loro/map_record.rs
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-core/src/account/notes.rs
```

`LoroDoc::decode_import_blob_meta` reads no header alone. For a
snapshot it builds a throwaway document and decodes the blob's whole
change store into it, checking every block's checksum and reading every
block's header; for updates it parses every change. It is also the only
public way to the blob's mode and start frontiers. Asked before an
import, it makes the import read the blob twice.

So the two checks that need it, `horizon::reaches_cut` and
`map_record::cuts_where_this_record_starts`, ask first whether the
document is blank, and a blank one is answered without reading the
blob. That is every row decode (`from_local`, `from_checkpoint`) and
the first import of `for_editing`. Nothing is lost: on a blank document
`LoroDoc::import` makes every check the metadata makes (the envelope
checksum, the same change-store or updates decode, the same refusal of
outdated formats), and a failed snapshot import resets the document to
empty. Unreadable bytes are still `MalformedBytes`, and the document
stays blank
(`an_unreadable_row_leaves_a_blank_document_blank_to_open_a_good_one`).
That test's three rows (garbage, a flipped byte, a truncation) are
refused at Loro's envelope, on its magic bytes or its xxh32 checksum,
before any decode; the reset after a decode that fails inside a valid
envelope (`fast_snapshot.rs:250-254`, loro-internal 1.16.0) is read
from the source, and no test reaches it, since forging the checksum is
not worth a dependency. The unit tests beside each check pin the order: a blank document is
answered `Some(true)` for bytes the metadata refuses.

"Blank" is an empty version, which counts only applied changes. A
document holding nothing but a parked delta reads as blank, and Loro,
for which the delta's containers already make it not empty, parks a
checkpoint beside the delta rather than open it; the order of the check
does not change that
(`a_checkpoint_after_a_waiting_delta_in_the_same_blank_document_parks`).
The sync layer does not meet it through a delta of which nothing
applied: it stores no document of a record that took nothing, so a
checkpoint after such a delta opens into a blank document that holds
nothing (the trap "A local export leaves out an import still waiting",
above). A row that applied in part on a blank document is stored with
what applied, and a checkpoint holding the note's whole history imports
into it and releases the rest
(`a_row_applied_in_part_on_a_blank_document_waits_for_its_checkpoint`).
Only a hand-made row reaches that case: a device's row holding a note's
first change carries every change after it.

What it is worth, timed in release on the 200-line note of
`keystroke_over_a_session.rs`, the metadata read and the decode
interleaved on the same row:

```text
keystrokes held            0     400     800    1200    1600
from_local (no read), µs  110     872    1694    2587    3618
metadata of the row       45      50      64      82      98
its updates, imported     52     135     208     279     358
metadata of the updates   29      47      62      77      92
```

The read cost a fresh row 40% more than its decode and a typed-in one
3-6%, inside the ±30% band the measurement row is read with; it added
a quarter to a half to the import of a full row's updates that
`for_editing` makes.

**A document holding history still reads the metadata, and the read
stands on every path.** Its answer needs the mode and the start
frontiers. Four paths import into such a document. On three of them the
bytes are updates this process has just exported, so the read can only
answer "readable", and the import then parses them again: the second
import of a compacted row's `for_editing`, a keystroke's delta into the
store's kept copy (`merge_edit`), and an arrived edit into the open
session (`refresh_open_note`). The fourth is a pull's row merged into
the stored note (`apply.rs`), which may be a checkpoint and needs the
answer.

```text
release, the same note, µs, median of 50, the read and the operation
interleaved, 0-1,600 keystrokes held
path                        the read  what the person waits for  share
compacted row, for_editing   14-65    the whole reopen 410-5,376  1.2-3.5%
keystroke, merge_edit        12-21    the steady Edit 843-1,420   1.3-2.0%
arrived edit, typed session  12-14    export + import 419-2,372   0.6-3.1%
arrived edit, nobody typed   14-21    the whole refresh 498-1,810 1.1-3.0%
pull into the held note      13-15    its import 240-2,567        0.5-5.5%
```

The read is a fixed cost of about 10-20 µs on a one-keystroke delta,
and grows with the changes since the root on the reopen. A way past it
for the first three paths would hand a document the other document
rather than bytes, export the updates it lacks and import them without
the check. It is not built: nowhere is the read a tenth of what the
person waits for, and a second import path is code a reader has to
trust. The arrived edit into a note nobody typed in is past a tenth only
against the export and the import alone (9-12 µs of 84-95 µs); what the
person waits for is the whole refresh, which first decodes the row the
pull wrote (`read_note`) and then writes the note back through
`merge_edit`, which reads again. The pull keeps the read whatever its
share: the only other way to a row's mode is Loro's header read by hand,
a binary format this project does not own.

The rebuild is also what keeps a compacted note fast. The pull imports
into its own decode of the row, never into the kept copy, and the next
`merge_edit` opens the row for editing again. Fed another device's
edits directly, a compacted copy's keystroke import grows from about
150 µs to about 1,000 µs over 1,600 keystrokes in the probe; rebuilt,
it stays at about 35 µs. Importing a pull straight into the kept copy
would save a decode and pay that.

The steady Edit is the application's (the toolbox row
`keystroke_over_a_session`, arms A and D); the other figures come from
a probe on Loro alone, not kept, with a second device typing one
character into the note at each step for the arrived edit and the pull.
With that second device's edits in the row, a compacted reopen takes
about twice as long (1.4-10.9 ms) and its read 35-226 µs, still
2.1-2.5%.

### A map record's cut is refused by the crate, never by Loro

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/map_record.rs
    - core/crates/keepclone-sync/src/apply.rs
```

A device that still holds the history a cut dropped imports that cut
**cleanly** — no error, nothing pending — and comes out still holding the
very changes the cut exists to be rid of. Measured against loro 1.16, and
it is why `MapRecord::import` compares the blob's `start_frontiers` with
its own `shallow_since_frontiers()` and refuses anything else as
`BehindCut`. Reachability, which a note's `horizon::reaches_cut` asks, is
the wrong question here: a *reachable* cut is exactly the dangerous case.
A blank record still opens from any checkpoint, which is what a rebuild
and a fresh device need.

### `ExportMode::Snapshot` on a shallow document is shallow, at the same root

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/map_record.rs
    - core/crates/keepclone-sync/src/records.rs
```

Exporting a full snapshot of a document that has already cut gives a
shallow snapshot at that same root, not a history Loro no longer has. So a
record keeps its root through `export_local` → `sync_records.document` →
`from_local`, and its own cut echoed back from the server compares equal
to its root and imports as a no-op. Without that, every pass would see a
foreign cut and rebuild — a cut chasing its own tail, once per device, for
ever.

### A cut keeps every change a peer holds at the record's frontier

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/map_record.rs
    - core/crates/keepclone-sync/src/account_records.rs
```

`cut()` is `ShallowSnapshot(own frontiers)`, and Loro cannot cut inside a
change: every change an op of the frontier belongs to stays in the bytes,
whole. Probed against loro 1.16 three ways — import a foreign history then
cut, and the name is still in the cut; import two deltas of one peer then
cut, and it is still there, because Loro merges a peer's consecutive
changes into one; import, then **write locally**, then cut, and it is
gone, because the local write depends on everything imported and is the
only frontier left.

A purge or a rename is the third case, which is what makes the cut sound.
A merge of another record is the first, so merging a losing record by
importing its changes ships a cut that keeps exactly what it was for. The
merge replays that record's **entries** through the adopted record's own
view instead, so what the adopted record takes in is this device's own
writes and none of the other's history.

### A rebuild that compares values silently undoes another device's write

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/map_record.rs
    - core/crates/keepclone-sync/src/rebuild.rs
```

The keys a rebuild writes back come from the **changes** the cut does not
hold, never from comparing the rebuilt state with the held one. A value
another device wrote that this one only read differs between the two
states and has no change here: writing it back would reinstate the value
this device happened to be holding over the one the cut carries, on a
device that did nothing. Driven by the rebuild keeping an offline rename
and leaving a rename it never touched alone.

### A rebuild needs the value this device started from, not two values

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/map_record.rs
    - core/crates/keepclone-document/src/account/labels.rs
```

Where a rebuild meets a label both sides hold, this device's entry and
the cut's are not enough to merge its name and state one by one. "Trashed
here, renamed in the cut" (own `trashed(errands)`, cut `active(chores)`)
and "renamed and trashed here, the cut left it as it was" (own
`trashed(chores)`, cut `active(errands)`) are the same pair of shapes and
need the name from opposite sides. A two-value rule undoes a device's own
rename-then-trash, or its own restore, whenever another device cuts the
record for an unrelated reason. The third value is the entry at the
newest version both hold — the version `keys_beyond` already reads from —
and `Labels::replay` takes each part from the side that changed it since
then
(`a_rename_then_a_trash_made_here_survives_a_cut_of_another_label`,
`a_restore_made_here_survives_a_cut_of_another_label`).

**`fork_at` cannot read it on a cut record.** Loro 1.16 answers
`Not implemented: fork_at on shallow docs` for every record that has been
cut, which is nearly every labels record. `MapRecord::values_at` forks
the whole record and checks the fork out at that version instead; a
checkout reaches any version from the shallow root on, the root itself
included (`a_rebuild_answers_what_this_device_held_where_it_last_agreed`).

### A checkpoint's raw bytes carry the names in the clear

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/map_record.rs
```

Loro does not compress a map record's history away at these sizes, so a
label's name is findable in the bytes of an uncut checkpoint by a plain
byte search. That is what keeps the proof honest: the same `holds(bytes,
name)` helper finds the name in an uncut record and not in the cut one, so
a test that says the name is gone cannot be passing because the search
never worked.

### Loro clamps a stamp older than the document's newest change

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/loro/document.rs
```

A commit stamped earlier than the newest change the document holds is
recorded at that change's time
(`a_stamp_older_than_the_history_reads_as_its_newest`). A device whose
clock is behind still writes a valid history, but a test that ages a
device must write the aged edit before the device imports anything newer.

## Decisions taken with the crate

The plan's D-items, as built. *maintainer* is a call the maintainer
made on 2026-09-16 or 2026-09-17; *orchestrator* the orchestrating
session's design on the maintainer's instruction; *prep* was taken in
the task's preparation or execution without the maintainer and is open
to veto.

```yaml
D1:  loro = "=1.16.0", in this crate's manifest only (ADR-0010)
D2:  labels and attachments add-wins, tagged keys (above)
D2a: an attachment's reference is its add's value; the newest add wins
D3:  the payload generation stays 1: the CRDT note is what generation 1
     means for a note (doc/architecture/versioning.md)
D4:  markers are text after leading spaces; "* " on the space becomes
     "• "; a return continues with the spaces and the next marker, those
     being the automatic commit, renumbering up to the first number
     already past the new one (E); the backspace right after, or a
     return on a line of only spaces and a marker, removes both and
     leaves an empty line; Enter Enter Backspace keeping the later
     number an intended difference (B4.1)               # maintainer
D5:  show_checkboxes is a register; showing mints the missing keys and
     placements; hiding orders the text, moving only the lines out of
     order, and clears ticks, keys and placements in one commit,
     optionally deleting ticked lines first               # maintainer
D6:  a tick moves nothing; the checked section is a view in the order;
     a ticked line is not draggable; ticking a flat line ticks its
     family                                               # maintainer
     a ticked item holds only ticked nested items: unticking a nested
     row unticks its ticked flat line in the same commit; not the
     converse (2026-09-17, checked on Keep); after an import, undo or
     redo the session unticks a ticked item holding an unticked row, in
     a commit outside undo                                # maintainer
D7:  a join keeps the first line's attributes; characters merge across
     lines; Keep's dropped "x" a known difference; an upper line with
     no characters simply goes (F 5.2)                    # maintainer
     that for any lower line, not only a heading                # prep
D8:  updated_at is derived from the changes, not a register: the newest
     change that is not a change of place (ADR-0039 r22). A move
     commits the rank alone, outside undo, marked by a commit message,
     stamped now like every commit; the walk steps past such changes,
     and a checkpoint's cut ends on none                        # prep
D9:  the state-size gate: a checkpoint at most 4x the body's UTF-8, a
     keystroke's delta at most 512 bytes. Passes with keys and
     placements: 1.36x and 103 bytes (doc/adr/0039-a-note-is-a-crdt-
     document-of-our-own/state-size.md); a note grown large is copied
                                                          # maintainer
D10: plaintext() and nothing more for search; no index here
D11: a drag carries a flat line's family, ticked members included, by
     key; it writes placements, never text; the line takes the level of
     the row below its gap (4.2); rows of the unchecked view  # maintainer
     one placement per moved line, never a member's       # orchestrator
     a nested landing right before the row below the gap        # prep
D12: registers by Lamport then peer id; an empty checklist is an empty
     body, "add item" creating the first item after the last unticked
     family; one empty line becoming one item on show     # maintainer
D13: typing grouped into steps, an automatic edit its own; the session's
     group, an injected clock, 1000 ms from the first edit # maintainer
D14: a caret crosses an import as an anchor               # maintainer
     it stays before a remote insert exactly at it        # maintainer
     on a line's start it keeps to the character after it       # prep
D15: backspace at an unticked flat item's start joins the item above in
     the unchecked view, as a cut where it is not the line above; an
     unticked nested line outdents; a ticked line's backspace writes
     nothing                                              # maintainer
D16: a rank orders a line among its siblings; ADR-0015's function ported
     (src/rank.rs); the rankless sort and tie re-ranking  # maintainer
D17: the X on a top-level row removes it and every row nested under it
     on screen, one commit, one undo                       # maintainer
D18: a ticked nested row under an unticked flat line follows a context
     row for that line in the checked section             # maintainer
     the row's shape (ChecklistItem.context, once per run)      # prep
D19: a checklist line has a key; a nested line names its parent's key;
     parent and rank are one placement, written whole; concurrent moves
     of one family never split it                          # orchestrator,
                                                           # on the maintainer's objection
     keys minted from a \n's id; the unreadable, shared-key and cycle
     reads                                                      # prep
D20: return at the end of an item with lines under it makes the first of
     them (C)                                             # maintainer
     a return inside such an item makes its tail the first      # prep
D21: forward delete at a checklist row's end writes nothing # maintainer
     a character it deletes is typing; a join or no-op an operation
                                                                # prep
D22: a return inside a line's characters gives both halves its heading
     (F 5.1); at the end the new line is plain            # maintainer
     the same with checkboxes shown; a paste's line breaks alike  # prep
     a return or each pasted line break on a ticked item makes a ticked
     item; a paste unlike Keep, for consistency           # maintainer
D23: outdent places the rows below it in its family under it, and may
     change the checked section's context rows for ticked ones;
     delete_checked_items places a deleted line's unticked lines where
     it stood, defensive: no local operation leaves that state  # prep
     a join or cut removing a line places the lines under it under the
     survivor's family head, after the lines already there, also when
     the survivor is a nested row                         # maintainer
D24: a checklist shows one level; an operation on a nested row treats it
     as one item: before a drag, tick, untick, outdent or the X, the
     lines the data keeps under it go under its parent where they render
                                                          # maintainer
carrier: a line attribute is a mark on its \n whose value names that
     \n (above)                                           # maintainer
paste:  a paste with line breaks at an item's end copies the item's
     attributes onto the inserted \n before the caret, as a return inside
     does                                                       # prep
     at the end of an item with lines under it, the first pasted line
     extends the item and each further one is a nested item at the top
     of its nested items, in order                        # maintainer
fields: the note's registers are typed fields, read by one rule each
     in src/loro/registers.rs; a broken one is BrokenNote, held at the
     sync crate's edge, never read as a default; the colour is never
     held (ADR-0039 r23)                                  # maintainer
skips:  a field write the note already reads as writes nothing, compared
     as typed values: an absent flag and a stored false are one reading
                                                                # prep
```

## What is deliberately not here

- **Search.** `plaintext()` is all it gets; an index the shells query
  belongs to a task of its own.
- **The wire.** No envelope, no padding, no `format` constant, no record
  type and no horizon constant: the sync crate owns them and hands the
  horizon in.
- **The notes list's order.** `rank` is a field and ADR-0015 stands;
  `Rank::between` is public so the facade can mint it with the same
  function, and `Rank::before_all` so a new note and a fork's copy can
  go first.
- **Line identity beyond the checklist.** No block, no id per line, no
  movable list, no move primitive, no `updated_at` register. A key names
  a checklist line to the lines placed under it, exists only while
  checkboxes show, and nothing outside the checklist reads it.
- **A whole line selected from its start handing its attributes on**
  (Text and marks, above): an open follow-up.

The commands — the tests, the wasm build, the state-size example, the
playground — each have a row in [`doc/toolbox.md`](../../../doc/toolbox.md).
