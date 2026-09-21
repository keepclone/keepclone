# The note editor

One screen, one `TextField` over the whole body, and no editor package
(`ADR-0039` r12). Everything that decides what typing *means* is the
core's; what is here is the mapping between two counting systems, the
rule for when the field may be written to, and the chrome around it.

The slice is [`slices/editor/`](../slices/editor/editor.md).

## The shape

```text
SC  what is pinned and what scrolls

┌──────────────────────────────────────────────┐
│ AppBar   scrolledUnderElevation: 0           │ PINNED
│                       [ Pin ]  [ Archive ]   │ rounded pills
└──────────────────────────────────────────────┘
│ ONE scroll view, horizontal inset 16         │
│   45dp                                       │
│   Title           hint "Title", wraps        │ SCROLLS
│                              [x] Clear title │
│   24dp                                       │
│   the body — one TextField, pitch 1.25,      │
│   placeholder "Note" while the body is empty │
│   (work) (home)       label chips            │
├──────────────────────────────────────────────┤
│ bottom strip, padded by viewInsets.bottom    │ PINNED, rides
└──────────────────────────────────────────────┘   the keyboard
```

The title and the chips are inside the scroll view because Keep scrolls
them away with the body. Only the app bar and the strip are outside it.

## No keystroke waits for the core

An edit is a durable commit in the core, 11–17 ms of it. A field that
awaited that before drawing the character would stutter, and — worse —
rewind, because an answer carrying older text arrives after the person
has typed two more characters.

So the field is **optimistic**: the value the platform reports is
accepted, the operations it became are sent in order and not awaited,
and the frame is already drawn.

```text
SD  one keystroke

 key ─▶ field ─▶ frame drawn
          │
          └─▶ edit ─┐ (not awaited, but ordered)
              hold ─┘
          reply ─▶ read, never written back unless the core says it moved
```

`_shown` is the text the shell last accepted from the platform, and it
is the diff baseline. The field and the core can part in exactly four
ways, each of which sets a reconcile and nothing else does:

```yaml
automatic:  the answer says the core changed the text beyond the
            operation — "* " became "• ", a return continued a marker
            and renumbered the lines below
refused:    the core would not take the operation, so the field is
            showing a character the note does not have
remote:     NoteChanged { Remote } — another device's edit landed
notOpen:    the session is gone, so the note is reopened and re-read
```

### A late answer may not rewind the field

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
```

A reconcile reads the note over the bridge, and the person keeps typing
while it is in flight. The text that comes back is therefore older than
the field the instant it arrives, and writing it in takes characters off
the screen that were typed after the read started.

A **generation** counts every value the shell accepted and every write
it made. The reconcile records it before the read and compares it after:
if it moved, the answer is discarded and the read is asked for again.
Under continuous typing it never writes, which is correct — it waits for
the gap between two keystrokes, which is tens of milliseconds, and that
is what makes it converge rather than fight.

This is the one defect `U009` left, and it is why an optimistic field
without the guard is worse than an awaiting one.

## Nothing is written into the field while a composition is open

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_body_controller.dart
```

Android restarts the input method **if and only if** a composing region
was open and the framework changed it, and a restarted IME throws away
the syllables being composed. The chain, in the pinned SDK (3.41.9):

```yaml
packages/flutter/lib/src/widgets/editable_text.dart
  4731-4750  setting controller.value synchronously calls
             _updateRemoteEditingValueIfNeeded
  3852-3862  any value differing from _lastKnownRemoteTextEditingValue is
             pushed with setEditingState
  276-282    the TextEditingController.text SETTER clears the selection
             and the composing range — so `.text =` is ALWAYS a
             composing change
engine/.../io/flutter/plugin/editing/TextInputPlugin.java
  506-528    setTextInputEditingState restarts the IME exactly when
             hasComposing() and composingChanged()
  488-501    composingChanged: the region's length moved, or a character
             inside it did
```

Two rules come out of it, and both are checked by the suite:

- **`TextEditingController.text` is never assigned in this slice.** Every
  write goes through `controller.value`, which keeps the composing range
  under the shell's control. `grep -rn "\.text = " mobile/lib/notes`
  answers 0, which is the cheapest way to ask it and is what `F113`'s
  done gate asks.
- **A reconcile is held while `value.composing` is valid** and runs at
  the first moment it is collapsed with nothing in flight. The reason it
  is waiting is remembered, so nothing is lost — the field simply shows
  text one word older than the core for that window.
- **The question is asked again after the awaits, not only before
  them.** A reconcile reads the note and resolves the anchor over the
  bridge, and a region can open during those two round trips. A region
  opening over text that does not change is the case nothing else can
  see: the delta is empty, so no generation moves and the guard below
  is blind to it. So the write re-reads `value.composing` immediately
  before it writes, and hands the reconcile back to the moment the
  region collapses.

### An operation names the view it was computed against

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/core/core_editor.dart
```

Holding the reconcile means the field is a round trip — or a whole
composition — older than the core, so **the offsets this shell computes
are against text the core has already moved on from**: the person types
at what they see, the shell converts that position against `_shown`, and
the core would be applying it to a body that already carries what the
other device inserted.

So every operation names the view it was counted in. `_view` sits beside
`_shown` and is taken from `Note.view` in the same statement that takes
the text — they are one fact — and `_sendEdit` and `_holdCaret` put it on
every command. The core reads the offset through everything that landed
after that view and applies it where the person pointed
(`core/doc/architecture/application-api.md`, "An offset is counted in the
view the operation names").

```text
SD  a character typed in the window

  field  "Oat milk", view 0     core   "oat Oat milk", view 1
  caret at 8 (the end), types "!"        the import landed, not drawn
    ops: InsertText(at: 8, "!"), view 0
                                         read through the import: 8 -> 12
                                         -> "oat Oat milk!"
```

Two rules follow, and both are in the suite — and one more holds on the
core's side, where a shell can see it only as an answer: an operation
that wrote something other than what its offsets described has all of it
counted as a change this shell did not make, so the view moves and the
next operation is refused rather than rebased through a log with a hole
in it.

- **`refresh()` does not take the view**, because it writes no text. Only
  `_show` does, where the field and the number move together.
- **`Failure.viewOutOfDate` is a reconcile and never a retry.** The view
  it names is gone and no wait brings it back; reading the note again is
  the whole answer, and it cannot loop, because that read hands over the
  view the next operation names. A line- or gap-indexed operation — a
  tick, a heading, a drag — against a moved view takes the same refusal:
  the core holds no copy of the text this shell drew, so a line number
  computed against it cannot be rebased, and no keystroke is ever
  line-indexed.

**What this does not close** is a *content* divergence rather than a
moved offset. A return on a line holding only a list marker deletes the
marker and inserts no line (`editor/lines.rs`, `marker.is_whole`), so the
field then holds text the core does not — which no offset transform can
repair. The edit answers `automatic`, so the reconcile that follows is
what puts the two back together.

Repainting the **marks** is not a write: bold over a selection changes
`Note.lines[].spans` and not the text, so the run list is refreshed and
`notifyListeners()` repaints it. No value write, no platform push, no
restart, and the selection stays where the person left it.

What a real keyboard does is the maintainer's by-hand gate: the emulator
that `U009` ran on never opened a composing region at all — every value
it reported carried `composing: [-1, -1]`, which by the chain above can
never restart input.

## The caret is held before somebody else's edit can land

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
```

A raw offset names a position, and after an import that position holds a
different character: the caret after "milk" slides four characters back
into the middle of a word when another device inserts "oat " at the
start.

`Command.holdCaret` answers an `anchor_id`, `Command.resolveCaret`
turns it back into an offset in the text as it is now, and the anchor
itself never crosses the bridge.

**The anchor has to exist before the news arrives.** The shell does not
control when a pass runs, so an anchor taken *after* a `NoteChanged`
names a position in the already-moved text — which is the raw offset
again. So one is held after every operation and every caret move,
fire-and-forget, and the newest `anchor_id` is the live one.

The cost is one unresolved anchor per keystroke in the session, which
`CloseNote` drops; there is no release command by design. If that ever
matters, dropping superseded anchors is the core's to do.

**A remote edit can still arrive before the first anchor answers** — on
a note just opened, or with the bridge busy. There is then no token to
spend, and the field keeps the offset it is drawing, clamped to the new
text. The caret slides, exactly as it would with no anchor at all;
what the anchor buys is every case after the first answer, which is all
of them once somebody has typed.

## `TitleInsert` folds a line break and does not say so

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/input/title_operations.dart
    - mobile/lib/notes/editor/open_note_editor.dart
```

`TitleInsert` turns `\r\n`, `\r` and `\n` each into **one space**
(`core/doc/architecture/document.md`, "Title, registers, sets") so that
a pasted paragraph reads as one line. The answer does **not** carry
`automatic`, so the one signal that normally says "the core changed more
than you asked" is silent, and the field would keep showing the line
break the title does not have.

A single-line field cannot be typed into this way; a paste can. So the
shell reads the text it is about to send: an insert holding a break sets
a reconcile before the answer comes back, rather than waiting for a flag
that never arrives.

## A session is closed by leaving, and by nothing else

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
```

**Trashing a note does not close its session, and neither does deleting
it forever.** There is no reaper: a session nobody closes keeps the
note, its undo stack and its carets for the life of the process
(`core/doc/architecture/application-api.md`).

That matters because trashing is a way *out* of the screen — the note
is trashed, the route pops, the state is disposed — and a screen that
took the trash as its goodbye would send `CloseNote` never. So every
exit goes through one place, and it goes through it **before** the flag
that says the screen is finished, which is what the pop's own
`leave` reads on its way past. `CloseNote` is sent exactly once,
whether the way out was the back gesture, the trash, a delete forever
or a restore.

## `Command.start` closes every editor session

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
```

A hot restart runs `Command.start` again, and that drops every open
note (`Failure.noteNotOpen` documents it, and so does `Failure.noSuchView`
for a view). The screen is still mounted, still holding a note id, and
every command it sends from then on answers `NoteNotOpen`.

The screen must **reopen rather than wedge**: any `NoteNotOpen` sets the
`notOpen` reconcile, which sends `OpenNote` again, re-reads the note and
carries on. Nothing else in the failure set is treated as a defect
either — `OffsetOutOfRange`, `NoSuchLine` and `NoSuchAnchor` are all
states the shell recovers from by re-reading, with nothing written.

## What the markup strip can show, and what it cannot

The heading controls draw which of the three is on; **the mark controls
draw no on-state at all**, and the difference is not an oversight.

A line's heading is on the note the core hands over, so it can be read
exactly. Whether bold is on is not: over a range it is whether every
character but the `\n`s carries it, which the runs do answer — but under
a *caret* it is the session's **pending toggle**, which is the session's
and never crosses the bridge. A control that is right over a selection
and guessing under a caret is worse than one that says nothing, so the
three marks are buttons and not toggles until the core offers the
answer.

## Where the rules are not

```yaml
not in Dart:   what a list marker is, when one continues, how numbered
               lines renumber, how typing groups into undo steps, what a
               checklist is, which notes a view holds
not batched:   no operation is coalesced or debounced before it is sent.
               The typing undo step ends 1000 ms after its first edit or
               at any non-character operation, and that is the core's
               rule — a shell-side batch re-decides it
not derived:   readOnly is a parameter of the screen. `Note` carries no
               `trashed` field, so the screen that opened the editor
               says which it is
```
