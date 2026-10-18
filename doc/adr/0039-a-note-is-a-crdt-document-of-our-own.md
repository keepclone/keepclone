---
id: ADR-0039
kind: decision
title: A note is a CRDT document of our own, and the core is its editor
area: client
status: accepted
built: partial
built_note: >-
  The document crate is built (F097): one body text with per-line
  attributes, a checklist line's key and its placement (parent and
  rank as one value), the one-level view, the empty body, every
  operation, grouped local undo, deltas and checkpoints; the facade
  edits it and the core's sync carries it (F098), and the phone's
  shell renders it (F100). Not built: the browser's shell (F099); a
  change of place still moves the edited time and is an undo step in
  an open note (r22, U023).
decided: 2026-09-16
revised: [2026-09-16, 2026-09-17, 2026-10-03, 2026-10-19]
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
  - id: r5
    kind: empirical
    claim: >-
      Loro fits the model: a rich text whose marks carry a character's
      style and, with a mark on a line's newline whose value names that
      newline, the line's attributes; shallow snapshots for compaction;
      timestamps on operations; a wasm-first build. Its youth is the
      risk; yrs is the mature fallback, whose text carries the same
      newline attributes and which costs the timestamps.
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
      hard, and that stays in each shell: one editable element over the
      body on the web, one text field over it on Flutter, each mapping
      its edits to core operations and rendering the core's state back.
  - id: r9
    kind: logical
    claim: >-
      Undo is the CRDT's local undo: it reverts this device's last
      operation and leaves what another device did in between, and it
      lives for the session, as Keep's does.
  - id: r10
    kind: empirical
    claim: >-
      Loro's encoding of a note is small enough to carry: on the one-text
      body with a key and a placement on each checklist line, after a
      realistic history of a 20,000-character note, a checkpoint was 1.36
      times the body's UTF-8 and a keystroke's delta 103 bytes, inside
      the gate of four times the body and ADR-0041's 512-byte floor.
    evidence: 0039-a-note-is-a-crdt-document-of-our-own/state-size.md
  - id: r11
    kind: empirical
    claim: >-
      Keep merges characters across lines: a line whose text and newline
      one device deleted while another typed into it keeps the typed
      characters, joined into the line above. One text CRDT does the
      same; the block model lost every edit the other device made to the
      removed line.
    evidence: 0039-a-note-is-a-crdt-document-of-our-own/one-text.md
  - id: r12
    kind: logical
    claim: >-
      One text maps to one native editable on the web and to one Flutter
      text field while checkboxes are hidden, so selection, composition
      and spellcheck are the platform's own. With checkboxes shown each
      line is a field of its own, which Keep also does: its selection
      stops at a checklist line.
  - id: r13
    kind: empirical
    claim: >-
      Loro's undo over moved containers broke on F097's first pass: 432
      wrong orders and 149 panics in 2,000 trials of one step holding
      several moves. With a tick moving nothing, the only move left is a
      manual drag, and a rank on each line serves it without a movable
      list.
    evidence: 0039-a-note-is-a-crdt-document-of-our-own/one-text.md
  - id: r14
    kind: preference
    owner: user
    claim: >-
      A note's body is one text with attributes per line, not a list of
      blocks. Showing checkboxes is a register on the note; a tick keeps
      the line where it is and the checked section is a view; when two
      lines join, the surviving line keeps the first line's attributes;
      list markers are text, recognised after the spaces a user typed.
  - id: r15
    kind: logical
    claim: >-
      A register is last-writer-wins by the CRDT's own order, Lamport
      clock then peer id. Every device resolves a concurrent write the
      same way and the order follows causality; an HLC beside it would
      add a field to every register for no case a note has.
  - id: r16
    kind: preference
    owner: user
    claim: >-
      Undo takes back ordinary typing in steps, not keystroke by
      keystroke, and an automatic marker edit is a step of its own.
  - id: r17
    kind: preference
    owner: user
    claim: >-
      A checklist line's place is a rank string on the line: a drag
      rewrites ranks and never the text, and hiding checkboxes puts the
      text into that order. An empty checklist is an empty body. Ending
      a list removes the marker together with the spaces before it.
  - id: r18
    kind: empirical
    claim: >-
      Keep keeps one copy of an item dragged on two offline devices, and
      an edit made to the item on either device stays with it at its new
      place. A drag that cut and reinserted the line's text gave two
      copies and left the edit where the line had been.
    evidence: 0039-a-note-is-a-crdt-document-of-our-own/one-text.md
  - id: r19
    kind: empirical
    claim: >-
      Keep keeps a line added on one device among a dragged item's nested
      lines with that item, wherever the other device dragged it. A rank
      per line with nesting read from position left the added line at
      the old place, under another item.
    evidence: 0039-a-note-is-a-crdt-document-of-our-own/one-text.md
  - id: r20
    kind: logical
    claim: >-
      A drag writes only the lines the dragging device knows, so a nested
      line follows its item under a concurrent drag only if it names that
      item. A key on the item, named by each nested line as its parent,
      does that. With parent and rank one value, the placement, moving a
      family writes the item's placement alone, so two concurrent moves
      of one family resolve on that one line to one of the two places,
      whole.
  - id: r21
    kind: preference
    owner: user
    claim: >-
      Concurrent moves of one family never split it. A checklist shows
      one level of nesting: an operation on a nested row treats it as one
      item, whatever the data keeps under it, and the X on a top-level
      row removes it with every item nested under it on screen.
  - id: r22
    kind: preference
    owner: user
    claim: >-
      A note's edited time says when what the note holds last changed:
      its text, pictures, labels, colour, pin or archive. A change of
      its place in the manual order is not an edit, as a drag in Keep
      leaves a note's edited time alone, and a place written into an
      open note is no step of its undo.
  - id: r23
    kind: preference
    owner: user
    claim: >-
      "Meta" is how the document stores a note's last-writer-wins
      registers, not a concept of the note. Each register is a field of
      its own with one type and one meaning; a write names the field
      with a value of its type. A stored note that breaks those types is
      a bug: held, never repaired or read as a default. The colour is
      the exception: an optional string any device may write, kept
      verbatim, of which this device writes at most 64 bytes.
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
  - name: "Blocks: a movable list of block ids with fields per id (built in F097's first pass)"
    rejected_because: >-
      It bought a stable identity per line and true moves. It paid with
      the merge Keep has: a line joined away on one device took every
      concurrent edit to it on the other. It needs one editable per
      block, so selection and composition stop at every line, and its
      moves ran into Loro's undo breaking over moved containers. With a
      tick that moves nothing, a true move serves only a manual drag.
  - name: "A drag as a cut and reinsert of the line's text (built in F097's second pass)"
    rejected_because: >-
      It needed nothing beyond the text, and paid in the two cases Keep
      gets right: the same item dragged on two devices came out twice,
      and an edit made to it concurrently stayed at the old place (r18).
      A rank per line costs one line attribute and a single text move,
      when checkboxes are hidden.
  - name: "A rank on every line, nesting read from position in the rank order (built in F097's third round)"
    rejected_because: >-
      It needed no identity per line, and paid twice: a nested line added
      on another device during a drag stayed at the old place under
      another item (r19), and a family dragged on two devices stayed
      whole only while every writer wrote all its members' ranks in one
      sequence. The newline's character id cannot name the item instead:
      an undo re-inserts the newline under a new id.
  - name: "A line's parent and rank as two attributes, nesting a family rewriting every member (F097's fourth-round plan)"
    rejected_because: >-
      Written as a consecutive pair, two devices placing one line would
      resolve both on the same device only by the order of their writes,
      and a family nested on a drop or by indent rewrote each member's
      parent, so a concurrent drag of the same family could split it. One
      placement value resolves whole, and nesting a family writes its
      head alone; the price is data that may nest deeper than the view,
      which the one-item rule keeps out of every operation (r21).
  - name: yrs, the Rust Yjs
    rejected_because: >-
      Mature and the widest ecosystem, but its operations carry no
      timestamps and garbage collection has to be off to keep history.
      It is the fallback if Loro fails, not the first choice.
  - name: Automerge
    rejected_because: larger states, slower, and weaker compaction, for the same merges.
  - name: super_editor or flutter_quill on Flutter
    rejected_because: >-
      Another package's document model to convert from; a text field over
      the core's body is the platform's own input, as Keep's is.
  - name: "The registers as a map from a key to a loose value, read by key"
    rejected_because: >-
      Nothing ties a key to its type and every key may be missing, so
      every reader decides again what a missing or wrong-typed value
      means: a note without a rank stands above every note a person
      placed, and each reader handles that case. Typed fields decide it
      once, where the document is read (r23).
  - name: "A struct of the registers as one field of the note"
    rejected_because: >-
      It keeps "meta" as a concept of the note under another name (r23).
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
  - core/crates/keepclone-document/**
  - core/doc/architecture/document.md
  - mobile/lib/notes/editor/**
  - mobile/doc/architecture/editor.md
  - doc/architecture/records.md
detail:
  - core/doc/architecture/document.md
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
  title:       plain text CRDT, one line; a pasted newline becomes a space, marks are refused
  fields:      each a register, last-writer-wins by Lamport clock then peer id,
               typed as "The note's fields" says (r23):
    pinned, archived, show_checkboxes: bool
    colour:      optional text (ADR-0033)
    rank:        a rank (ADR-0015); every note has one
    created_at:  Unix seconds; every note has one
    trashed_at:  optional Unix seconds (ADR-0013)
    copy:        optional {of: a note's id, cause: horizon | deleted_elsewhere}
                 (ADR-0027), stored as two registers, copy_of and copy_cause
  updated_at:  the edited time, is the newest change but a change of rank
               (r22), the max of both sides
  labels:      add-wins set of label ids (ADR-0017)
  attachments: add-wins set of blob references (ADR-0034's list, as a set)
  body:        one rich text CRDT; every line ends in its \n; an empty body holds no lines
body:
  character:   marks {bold, italic, underline}
  line:        attributes of the line, held on its terminating \n
    heading:   none | 1 | 2
    checked:   bool
    key:       a 64-bit value           # names a checklist line to the lines placed under it
    placement: {parent, rank}           # one value, written whole:
      parent:  none | a key             #   the line this one is placed under
      rank:    rank string (ADR-0015)   #   its place among the lines under the same parent
                                        # key and placement: none while checkboxes are hidden
                                        # the view shows one level: every line under a flat
                                        # line is a nested row of that line
  markers:     "* ", "- ", "1. " are text on the line, after any leading spaces
```

That is Keep's range and nothing past it, the range
[ADR-0006](0006-appflowy-editor-stays.md)'s `F062` cut AppFlowy back to.
It is a line attribute short of Keep in one place, quotes, which Keep does
not have either.

## The note's fields

**A note has fields, not a meta map** (r23). The document stores each
field as a last-writer-wins register in one map named `meta`; that is
how the fields are stored and nothing more. The core reads the map once, where it reads the note,
into fields of their own types, and writes a field by naming it with a
value of its type. No reader decides what a missing or wrong-typed value
means: the rule is decided here, per field, once.

```yaml
field            stored as                       absent            broken
pinned,          a bool                          false             any other value
 archived,
 show_checkboxes
colour           text, kept verbatim             none (Default)    never
rank             text, a rank (ADR-0015)         broken            not text, empty, outside
                                                                   a-z, or ending in 'a'
created_at       an integer                      broken            not an integer
trashed_at       an integer                      not in the trash  not an integer
copy_of +        two texts; the cause horizon    both absent:      one without the other,
 copy_cause       or deleted_elsewhere            no copy           not text, an unknown cause
```

**Every note has a rank and a creation date.** The note's creating change
writes both, outside undo, so no undo takes either away; a copy carries
the creation date of the note it was made from and is ranked when it is
made. A register under a name no field has is never read.

**A stored note that breaks its types is a bug, and is held.** The CRDT
map holds whatever a writer put there and the server cannot check a
ciphertext, so the check is the reader's. A pulled row that leaves a note
breaking a rule is held as a row that does not read, under
[ADR-0024](0024-unapplicable-records-are-quarantined.md)'s quarantine,
and the note this device holds stays as it was; nothing repairs the
note or reads a default in place of the broken field.

**The colour is never held** ([ADR-0033](0033-note-colour-is-a-hex-rendered-per-brightness.md)
r5). Any text is kept and re-sent verbatim, and the shell paints a
colour it can read and nothing otherwise; a stored value that is not
text reads as Default. This device writes a colour of at most 64 bytes:
a shell sends a `#RRGGBB` or nothing, so a longer one is refused as a
defect. A colour another device wrote is kept as it arrived, whatever
its length.

## The body is one text

The maintainer settled this on 2026-09-16, after trying the block model
in a playground. A note's body is a single text; a line is what lies
between two newlines, and **every hard line is one item** when checkboxes
are shown, a soft-wrapped line belonging to its item.

**A line's attributes sit on its newline.** Each is a mark over exactly
the `\n` that ends the line, of a kind that never expands to text typed
beside it, which is Quill's convention; every line ends in its `\n`, the
last one included, so each has one to carry them, and a body with no
lines is empty. **The mark's value names the `\n`
it was set on**, and a run of one value covering several newlines
applies only to the one it names. A bare mark took in a `\n` typed
concurrently at its edge, so a return beside a ticked line came out
ticked; a map keyed by the newline's character id lost the attributes
of every line an undo brought back, because Loro's undo re-inserts text
under new ids. Marks, unlike that map, come back with an undo.

**When two lines join, the surviving line keeps the first line's
attributes.** Joining deletes the first line's newline, so the survivor's
newline is the second line's and the join writes the first line's
attributes onto it. The maintainer's check on Keep is what this rests on
(r11; [`one-text.md`](0039-a-note-is-a-crdt-document-of-our-own/one-text.md)):
the characters another device typed into the joined line survive, where
the block model lost them.

**Checkboxes are a register, not a derivation.** `show_checkboxes` is a
field of the note. **A tick sets `checked` and moves nothing**: the checked
section is a view, so unticking puts a line back where it always was, and
a checked line is not dragged. A ticked nested line whose parent is not
ticked is shown in the checked section under a greyed copy of that
parent, which stays among the unticked items, as in Keep.

**A checklist's order is a rank on each line** (r17), a rank string of
[ADR-0015](0015-ordering-via-rank-strings.md), **and a nested line names
its item** (r19, r20). While checkboxes show, a line carries a key and a
placement: the key of the line it is placed under, none for a flat line,
and a rank among the lines placed under the same parent. **Parent and
rank are one value**, written whole, so two concurrent placements of one
line resolve to one of the two, in Loro's order, never to one device's
parent with the other's rank. Showing checkboxes gives each line that
has none a key and a placement, in text order. A return mints a rank
between its item and the next. **A drag rewrites the placement of the
line it moves and never text.** A flat item carries every line placed
under it, ticked ones included, by its key, so a drag writes that
item's placement alone: the same item dragged on two devices comes out
once, whole, at one of the two places, the same on both; an edit made
to it elsewhere stays with it; a line nested under it on another device
follows it, which is what Keep does (r18, r19). **Concurrent moves of one
family never split it** (r21): a drop that nests an item with nested
lines under another item, and indenting such an item, also write that
item's placement alone, its lines keep naming it, and whichever of two
concurrent placements Loro's order picks moves the family whole.

**A checklist shows one level** (r21). The data may nest deeper than
that, since a family nested on a drop keeps its lines under its head;
the view renders every line under a flat line as a nested row of that
line. **An operation on a nested row treats it as one item**: before a
drag, a tick, an outdent or the X acts on it, the lines the data keeps
under it are placed under its own parent where they render, in the same
commit, so what a user sees is what the operation does. The X on a
top-level row removes it and every item nested under it on screen, in
one step. **The text moves in one place**: hiding checkboxes puts the
text into the checklist's order and clears keys and placements in one
commit, because without checkboxes the body is one editable whose order
is the text's. An edit made concurrently to a line that the hide moved
lands where the line was; that is accepted.

**An empty checklist is an empty body.** Removing the last item leaves a
body with no lines, nothing renders, and the shell offers an action that
adds the first item. Removing an item takes its own characters and its
own newline and changes no other line. With checkboxes hidden, an empty
body is an empty note, and the first character typed into it writes the
newline it needs.

**Markers are text.** `* `, `- ` and `1. ` are recognised after any spaces
the user typed before them, because Keep respects that indentation. A
return on such a line continues with the same leading spaces and the next
marker, as one automatic edit; a backspace right after it removes those
spaces and the marker together and leaves an empty line; a return on a
line holding only spaces and a marker ends the list the same way, removing
both.

## Why the core is the editor

The maintainer does not need AppFlowy, and the range above is small
enough that a backend owning every operation is a bounded piece of work:
insert and delete text, split and join lines, toggle a mark, set a
heading, show checkboxes, tick, indent, drag. The rule the Dart tree
worked hardest for, that a backspace undoes the automatic list marker a
soft keyboard just made, is one operation in the core rather than an
interceptor in a package.

With one backend there is one editing logic. A shell contributes the
input layer only. One text maps to one editable element on the web and
one text field on Flutter while checkboxes are hidden, so selection,
composition and spellcheck are the platform's own; each edit maps to core
operations and the core's state renders back. With checkboxes shown a
line is a field of its own, as in Keep, whose selection stops at a
checklist line (r12). This constrains the product: a shell cannot have an
editing behaviour the core cannot express. For Keep's range that
constraint is cheap.

**Undo groups typing.** Ordinary typing is taken back in steps rather
than a keystroke at a time, which the playground's one-step-per-keystroke
showed to be wrong; an automatic marker edit is a step of its own, so the
backspace after it can take exactly that back (r16).

## Why a CRDT, and why now

The [2026-09-07 assessment](../design-notes/2026-09-07-crdt-assessment.md)
said no under the scope it had, and named its costs: no stable block ids,
Rust per platform, weeks binding an editor to a CRDT document, and the
retention tension. The rewrite removes the first three. A text CRDT gives
every character an identity, which is finer than a block id; Rust per
platform is now the architecture; and with the editor backend in the
core, the CRDT's operations are the editor's operations, so there is
nothing to bind. The fourth is answered in
[ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md).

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

Loro, pinned. Its rich text carries marks, on characters and on a line's
newline alike; it records timestamps on operations, which a history view
needs; and it compacts by shallow snapshot, which ADR-0040 relies on. It
is young and one company maintains it. The editor backend talks to a
trait, so if Loro is found wanting, yrs replaces it behind the trait at
the cost of the timestamps.

**A register's order is Loro's own**, Lamport clock then peer id, and not
an `(hlc, device)` pair as this record first said: every device resolves
a concurrent write alike, the order follows causality, and no register
carries a clock of its own. The price is that a write made later by the
wall clock, on a device that had seen less, can lose (r15).

## What this changes about checklists

[ADR-0007](0007-checklists-are-a-view.md) made a checklist a view over
paragraphs because AppFlowy left no other seam, and it forced the view
order to be the document order, which made the sink a move and needed a
rank to undo it. A checklist is still a mode over lines, now a register
of the note, and a tick is an attribute; the checked section is a view,
so a tick moves nothing. The rank comes back for another job: it is the
order a drag writes, so a drag moves no text. The four attributes it
kept inside `data` become the register and line attributes: `checked`,
and `indent` and `order` together as the `placement`, beside a `key` for
a nested line to name.

## Cost accepted

A dependency in the middle of the product, with a format that is the
crate's binary encoding wrapped in this project's envelope and versioned
by [ADR-0026](0026-payload-format-versioning.md)'s rungs. A document
carries its deleted text until compaction; a note grown large is copied,
since a copy is a new document without the history. A line's only
identity is the key it carries while checkboxes show, for its nested
lines to name; it is not a block, and the body stays one text. Hiding
checkboxes, the one edit that moves text into the checklist's order,
leaves an edit made concurrently to a moved line at the old place. Which
of two concurrent placements of one family wins follows Loro's order,
not which device was offline, where Keep let the offline device win. An
insert that lands inside a range another device deleted concurrently
survives, where Keep drops it (`one-text.md`). These and the other
intended differences are listed in
[`doc/differences-from-keep.md`](../differences-from-keep.md). Two
representations on the web, the core's text and the editable element's,
kept in step by a mapping.

## To change

Swapping the crate is the trait's job and a format rung. Widening the
range is an operation and a line attribute in the core, then rendering in
each shell. Giving the document back to a package is this decision over
again.

## Relations

Depends on [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md),
without whose core there is nowhere for one editor backend to live.
Supersedes [ADR-0006](0006-appflowy-editor-stays.md) and
[ADR-0007](0007-checklists-are-a-view.md) as said above; both keep their
reasoning, which was right about the package they were written for.
A checklist line's rank is
[ADR-0015](0015-ordering-via-rank-strings.md)'s rank string, minted by
its function ported to the core; the rebalance that record leaves unbuilt
is not owed here, a note holding tens of lines. There is no edge, for
the reason ADR-0007 gave: the two share a function, and an edge would
need reasoning this record does not make.

## Revisions

- **2026-10-19** — **A note's registers are typed fields** (r23), the
  maintainer's call of 2026-10-03, with the colour as RFC025 answered
  it (option e). "The note's fields" states the rule per field and the
  one rule for a stored note that breaks them: it is held, never
  repaired or read as a default; the colour is never held. Every note
  has a rank and a creation date, written by its creating change
  outside undo. The copy's registers are `copy_of` and `copy_cause`.
  The map keyed by register and the struct of registers move to
  `alternatives`. `built` stays `partial`, for what `built_note` names.

- **2026-10-03** — **A change of place is not an edit** (r22), the
  maintainer's call. Every write moved the edited time, so a
  drag, and every note a drop re-placed, came to the top of the Last
  edited sort and read as edited just now; a note open during the drop
  gained an undo step that sent its card to the front. Keep leaves the
  edited time alone on a drag; that is the one part checked against
  Keep. Pin, archive, colour and labels go on moving it, the
  maintainer's choice, unchecked against Keep. `updated_at` is no
  longer the newest change's timestamp alone (D8 in
  `core/doc/architecture/document.md`). Stamping a rank change with
  the note's older time is not shown to be enough: Loro merges a
  peer's changes within one second under the first one's timestamp,
  and an edit typed just after a drag has to keep its own time.

- **2026-09-17** — The note reaches the facade and syncs through the core
  (`F098`), with a checkpoint cut at the horizon; the convergence table's
  rows, the reorder row's one copy included, pass live.

- **2026-09-17** — **A nested checklist line names its item** (r19,
  r20). The maintainer reviewed F097's third round in a playground and
  against Keep, found that a line added under a dragged item's nested
  lines on another device stayed at the old place under another item
  where Keep keeps it with the item, and asked for it fixed whatever it
  takes; the design is the orchestrating session's. A checklist line
  carries a key while checkboxes show, a nested line its item's key as
  `parent`, replacing `indent`, and a rank orders a line among its
  siblings. A drag that keeps a family's shape writes the item's parent
  and rank alone; nesting a family on a drop or by indent rewrites every
  member's parent, its concurrent split accepted. The body stays one
  text without blocks, and hiding checkboxes clears keys and parents
  with the ranks. The rank per line with nesting read from position
  moves to `alternatives`. The same review confirmed the third round's
  other defaults and settled editing details the specification carries
  (a return on an item with nested lines, a forward delete at a row's
  end, renumbering, a heading split and joined). `built` stays
  `partial`; the revision is F097's fourth round.

  **Built by F097's fourth round, and corrected while it was built**, on
  the maintainer's objections relayed by the orchestrating session:
  parent and rank are **one attribute, the placement**, written whole,
  so a family nested on a drop or by indent writes its head's placement
  alone and concurrent moves of one family never split it, the split
  this entry accepted being withdrawn; which of two concurrent
  placements wins follows Loro's order (r20, restated). A checklist
  shows **one level**, an operation on a nested row treats it as one
  item, and the X on a top-level row removes every item nested under it
  (r21). The two attributes move to `alternatives`. Re-measured with
  keys and placements in the history, the checkpoint is 1.36 times the
  body and a keystroke's delta 103 bytes, so r10 carries those numbers
  and the gate passes
  ([`state-size.md`](0039-a-note-is-a-crdt-document-of-our-own/state-size.md)).
  The same round builds the editing details above and records the
  intended differences from Keep in
  [`doc/differences-from-keep.md`](../differences-from-keep.md); the
  specification is
  [`core/doc/architecture/document.md`](../../core/doc/architecture/document.md).

- **2026-09-17** — **The revision of the same day is built** (`F097`):
  ranks on the line carrier, minted with ADR-0015's function ported to
  the core, the drag writing ranks and a level, the hide moving the text
  into rank order, the empty body, lists ending with their spaces.
  `built` stays `partial`, for the facade, the sync and the shells.
  Re-measured with ranks in the history, the checkpoint is 1.31 times
  the body and a keystroke's delta 103 bytes, so r10 carries those
  numbers and the gate still passes
  ([`state-size.md`](0039-a-note-is-a-crdt-document-of-our-own/state-size.md)).
  A family dragged on two devices stays whole only because every drag
  writes its lines' ranks and the level in one sequence; that constraint,
  and the defaults taken while building it, are in
  [`core/doc/architecture/document.md`](../../core/doc/architecture/document.md).

- **2026-09-17** — **A checklist's order is a rank on each line**, the
  maintainer's call after reviewing F097's second pass in a playground
  and against Keep (r17, r18). Keep keeps one copy of an item dragged on
  two offline devices and carries an edit with the dragged item; the
  cut and reinsert did neither, and moves to `alternatives`. The model
  yaml gains `rank` on lines, and the drag's two accepted anomalies (a
  duplicate, an edit left at the old place) are gone; hiding checkboxes
  now moves text into rank order, with its own accepted anomaly. In the
  same review: **an empty checklist is an empty body**, so the body no
  longer always ends in `\n` (every line does); **ending a list removes
  the marker with its leading spaces**, where F097's preparation kept the
  spaces; a ticked nested line shows its unticked parent greyed in the
  checked section. Confirmed as built: the line-attribute carrier, a
  drag carrying the nested lines, grouped undo, carets as anchors, the
  view-aware join, and the anomalies of a tick lost to a concurrent
  join, the undo seam and an edit concurrent to a join's cut. Keep drops
  an insert made inside a range another device deleted and one text
  keeps it; the maintainer accepted that difference for now
  ([`one-text.md`](0039-a-note-is-a-crdt-document-of-our-own/one-text.md)).
  r13 and r14 are restated to match; `built` stays `partial`, the
  revision itself being F097's to build.

- **2026-09-16** — **The crate is rebuilt on one body text** (`F097`),
  and `built` moves to `partial`: the document exists, and nothing
  reaches it. Re-measured on the same history, the checkpoint is 1.23
  times the body's UTF-8 and a keystroke's delta 103 bytes, so the gate
  passes again and r10 carries those numbers
  ([`state-size.md`](0039-a-note-is-a-crdt-document-of-our-own/state-size.md)).
  The carrier for a line's attributes is a mark on the `\n` whose value
  names that `\n`, specified in
  [`core/doc/architecture/document.md`](../../core/doc/architecture/document.md)
  and stated in "A line's attributes sit on its newline" and r5; it was
  chosen during execution without the maintainer and is open to veto. The accepted anomalies of one text under
  concurrency (a line dragged on two devices comes out twice, an edit
  concurrent to a drag stays at the old place, a tick of a line joined
  onto is lost, a return at the seam of a concurrent undo) are on the
  same page.

- **2026-09-16** — **The body is one text with per-line attributes**, the
  maintainer's call after trying the block model in a playground (r14).
  Keep merges characters across lines and the block model lost a joined
  line's concurrent edits (r11); one text is one native editable (r12);
  Loro's undo broke over moved containers, and a tick that moves nothing
  leaves only a drag to move (r13). The model yaml replaces `blocks` with
  `body`; `show_checkboxes` joins the registers, which order by Lamport
  clock then peer id (r15); undo groups typing (r16). r4 (stable block
  identity) and r8 (a checklist is a block kind) are withdrawn, their
  ids retired; r5 and r7 are restated for the text; r10 now says it was
  measured on the block model. The block model moves to `alternatives`.
  `built` returns to `none`: what F097's first pass built is the block
  model, and the crate is rewritten under F097.

- **2026-09-16** — The crate is built (`F097`), and the state size is
  measured: after a history of 25,450 characters typed and 5,076 deleted
  across five sessions on 40 blocks, the checkpoint is 1.40 times the
  body's UTF-8 and one keystroke's delta 106 bytes, which passes the
  gate of four times the body and ADR-0041's 512-byte floor (r10;
  [`state-size.md`](0039-a-note-is-a-crdt-document-of-our-own/state-size.md)).
  Loro stays; yrs was not started. The document and its operations are
  specified in
  [`core/doc/architecture/document.md`](../../core/doc/architecture/document.md),
  including the one place the crate departs from the shape sketched here:
  the block order is a list of ids beside a map of fields, because
  Loro 1.16.0's undo breaks on several moves of container items in one
  step.
