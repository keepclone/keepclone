# The note editor

One screen and no editor package (`ADR-0039` r12): one `TextField` over
the whole body while the checkboxes are hidden, and a field per row
while they show ([Checklist mode](#checklist-mode)). Everything that
decides what typing *means* is the core's; what is here is the mapping
between two counting systems, the rule for what a write does to the
keyboard's open composition, and the chrome around it.

The slice is [`slices/editor/`](../slices/editor/editor.md).

## The shape

```text
SC  what is pinned and what scrolls

┌──────────────────────────────────────────────┐
│ AppBar   scrolledUnderElevation: 0           │ PINNED
│                       [ Pin ]  [ Archive ]   │ rounded pills
└──────────────────────────────────────────────┘
│ ONE scroll view                              │
│┌────────────────────────────────────────────┐│
││ the pictures, edge to edge, every row      ││ SCROLLS
│└────────────────────────────────────────────┘│
│   12dp, then everything below inset 16       │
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
them away with the body. Only the app bar, the strip and the `#`
picker are outside it; the picker follows its line
([below](#the-picker-stands-under-the-line-being-typed)).
The note's pictures are above the title, edge to edge and every row of
them, which is where Keep draws them; the packing is the card's
(`architecture/pictures.md`), so the two never disagree about a note.

## No keystroke waits for the core

An edit is a durable commit in the core, 11–17 ms of it. A field that
awaited that before drawing the character would stutter, and — worse —
rewind, because an answer carrying older text arrives after the person
has typed two more characters.

So the field is **optimistic**: the value the platform reports is
accepted, the operations it became are sent in order and not awaited,
and the frame is already drawn. Two values are drawn other than
reported, and still without waiting, because the core answers each
synchronously: a return that ends a list ("A return that ends a list is
drawn as the core will write it", below), and a title insert the core
folds or cuts ("A title insert is drawn as the core will write it",
below).

```text
SD  one keystroke

 key ─▶ field ─▶ frame drawn
          │
          └─▶ edit ─┐ (not awaited; BridgeCoreClient hands the
              hold ─┘  next to the core once the last has answered)
          reply ─▶ read, never written back unless the core says it moved
```

The offsets of each operation are counted as if the one before had
landed, so they are right only in the order they were sent. frb does
not keep that order (`core/doc/architecture/bindings.md`, "Two
`dispatch` calls are not ordered by frb"); `BridgeCoreClient` does,
one command at a time, and the field never waits for it.

`_shown` is the text the shell last accepted from the platform, and it
is the diff baseline. The field and the core can part in exactly four
ways, each of which sets a reconcile and nothing else does:

```yaml
automatic:  the answer says the core changed the text beyond the
            operation — "* " became "• ", a return continued a marker
            and renumbered the lines below — or an operation reshaped
            the checklist's rows, which only the answer can say; or the
            shell asked it itself, for a return that ends a list, which
            no flag announces
refused:    the core would not take the operation, so the field is
            showing a character the note does not have — until the
            read, which sends typing refused for its view again where
            the note did not move under it. A refusal no read cures
            sets no reconcile: it locks the editor, with no read
            ("A read no second read cures, a write the core will not
            store ... locks the editor", below)
remote:     a NoteChanged this editor did not send — another device's
            edit landed, or another surface on this device wrote the
            note: the label sheet opened from a chip or the more sheet
notOpen:    the session is gone, so the note is reopened and re-read
```

### The label sheet writes over the screen's client, not the session's

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_editor_screen.dart
    - mobile/lib/notes/editor/open_note_editor.dart
```

A write on a note an editor holds open raises `NoteChanged` for it with
a `Local` origin carrying the command's id, and the session skips the
ones whose id its own client sent. The label sheet the chips and the
more sheet's `Labels` open is handed `widget.core`, so each tap's
`ActOnNotes` reads as another surface's write, re-reads the note and
redraws the chips while the sheet is still open. Handed
the session's client instead, every one of them would read as the
editor's own and the chips would stay as they were until the note was
opened again. The editor's session gains nothing for the sheet; when
the sheet closes the screen reads again the labels the `#` picker
draws from, so a label made in the sheet is offered at once, to a
`#token` already under the caret as much as to the next one typed.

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

## A write keeps the keyboard's composition where its characters stand

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_body_controller.dart
    - mobile/lib/notes/editor/input/composing_region.dart
```

Android restarts the input method **if and only if** a composing region
was open and a value the framework writes changes that region's length
or any character inside it. A restart loses the keyboard's state for
the word — its suggestions, a half-built syllable — and not the
characters: they are the field's value, and the core already holds
them. The chain, in the pinned SDK (3.41.9):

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
  655-697    the state it compares against is also taken from every
             value the IME sends up, so it is the field's own value
engine/.../io/flutter/plugin/editing/InputConnectionAdaptor.java
  564-579    the IME hears a write as updateSelection, which Android
             skips when neither the selection nor the region moved
```

So a change after the composed word reaches the keyboard as nothing at
all, a change before it as the selection and the region shifted
together, and only a change to the word itself, or a region cleared,
restarts it. There is no framework-side way to finish a composition:
the IME ends one, and the shell can only clear it.

**Waiting for the region to close is not an option**, because a soft
keyboard decides when it closes. SwiftKey keeps the last word composing
until the caret moves, so a field that wrote nothing while a region was
open would draw nothing — another device's edit, a row's new level
after an indent — until the person tapped somewhere.

The rules that come out of it, each checked by the suite:

- **`TextEditingController.text` is never assigned in this slice.** Every
  write goes through `controller.value`, which keeps the composing range
  under the shell's control. `grep -rn "\.text = " mobile/lib/notes`
  answers 0, which is the cheapest way to ask it and is what `F113`'s
  done gate asks.
- **Every write carries the open region through the change**
  (`input/composing_region.dart`, applied in
  `NoteBodyController.writeValue` and the title's write). The one change
  `diffTexts` finds between the field's text and the core's decides it:
  a change that ends at or before the region shifts it by what landed,
  one that starts at or after its end leaves it, and one that reaches
  into it clears it. The diff is exact, so a carried region names the
  same characters by construction, and the engine never restarts over
  it. A cleared region is the accepted cost of a change to the word
  itself: the core's text is drawn, and the keyboard starts the word
  afresh.
- **A change against either end of the word is not a change to the
  word.** `Wond` becoming `WondREMOTE`, `xWond` or `Wondtail` keeps
  `Wond` composing, and the caret, which the core keeps before text
  another device inserts exactly at it ("Anchors: a caret across an
  import" in `core/doc/architecture/document.md`), stays at the
  word's end: `Wond|REMOTE`, with the keyboard still offering `Wonder`.
  A suggestion taken then replaces `Wond` and leaves what landed after
  it — `Wonder er` when another device typed `er` there. That is the
  accepted price of not restarting the keyboard on every such write.
- **A region the written caret does not touch is cleared**
  (`NoteBodyController.writeValue`). Where the same word stands twice
  the diff can carry the region onto the copy the person is not typing
  in — `Wond Wond`, the second composing, with `Wond ` inserted at the
  start — while the caret, from the core's anchor, stays on the one
  they are.
- **Two remote changes on both sides of the word clear it.** The diff
  finds one change, and one spanning both sides reaches into the word;
  the restart costs the keyboard its suggestion and nothing else.

The reconcile therefore runs whether or not a region is open, and the
generation guard below is what keeps it from rewinding a word being
typed: a value reported during the read moves the generation, and the
answer is discarded.

### An operation names the view it was computed against

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/core/core_editor.dart
```

A reconcile waits for every operation in flight, so the field is at
least a round trip older than the core, and **the offsets this shell
computes are against text the core has already moved on from**: the person types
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
- **`Failure.viewOutOfDate` is a reconcile, and the refused command is
  never sent as it was.** The view it names is gone and no wait brings
  it back; reading the note again is the answer, and it cannot loop,
  because that read hands over the view the next operation names. What
  was typed is not lost with it: where the note did not move under the
  typing, the read's view carries it in again, once ("Typing refused
  for its view is sent again where the note did not move", below). A
  line- or gap-indexed operation — a tick, a heading, a drag, the
  backspace at a checklist row's start — against a view the body moved
  since takes the same refusal and only the read: the core holds no copy
  of the text this shell drew, so a line number computed against it
  cannot be rebased. A change to the title alone moves no line, and the
  operation goes through. The row-start backspace is not typed text, so
  it is not sent again and that keystroke is lost.

**What this does not close** is a *content* divergence rather than a
moved offset: a field holding text the core never wrote, which no offset
transform can repair. A return on a line holding only a list marker is
the one a keystroke makes, and the field draws the core's text for it
before the frame ("A return that ends a list is drawn as the core will
write it", below).

Repainting the **marks** is not a write: bold over a selection changes
`Note.lines[].spans` and not the text, so the run list is refreshed and
`notifyListeners()` repaints it. No value write, no platform push, no
restart, and the selection stays where the person left it.

A reconcile asked for while something is in flight does not run then, so **whatever answers an operation asks for it
again**. A keystroke's reply does, and so do a checklist operation, a
mark or heading (`_styled`) and a picture (`_picture`) once their answer
is in; otherwise a refusal, or another device's edit landing meanwhile,
waits for a keystroke that may never come.

What a real keyboard does is the maintainer's by-hand gate: the emulator
that `U009` ran on never opened a composing region at all — every value
it reported carried `composing: [-1, -1]`, which by the chain above can
never restart input.

### Typing refused for its view is sent again where the note did not move

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
    - mobile/lib/notes/editor/widgets/say_why_disabled.dart
```

Every shell owes this resend, to the same condition
([ADR-0043](../../../doc/adr/0043-an-edit-is-counted-in-the-note-the-app-showed.md)
r6 and r7); this section is how the Flutter shell does it.

A view is **retired** when the core drops the note's log: a close and
reopen (one `CloseNote` ends the session, whichever screen sent it; the
copy review closes every note it opened as it goes and never sends a
close later), a `Command.start`, a fork reset. Every operation sent from the first refused one to the read
names that same view, so every one is refused too — a burst, with
`NoteNotOpen` at its front where the session was closed under it. The
core is right to refuse (no log relates a retired view to the
document), and the read that answers it would draw the note without
the burst: the field is the only record of what was typed. Keep never
takes back a character a person typed.

So the editor keeps, for the body (rows included) and for the title,
the text the first typed value refused `ViewOutOfDate` or `NoteNotOpen`
since the last draw was counted in, and every typed operation refused
after it, in the order sent. When the reconcile's read stands:

```yaml
the read's text is that text, in every field the burst touched:
  nothing moved under it. The read's view is taken without writing
  the field, and the refused operations are sent again against it,
  in order and as they were sent: each was counted in that text with
  the ones before it applied, which is what the new view holds. So a
  backspace is still a backspace, a burst at two places touches
  nothing between them (a row there keeps its tick and its id), and
  the undo steps are the ones the typing made. The read after the
  answer draws, and finds nothing to write; the caret and the
  keyboard's region are never touched
it is not:
  the note moved — a fork reset, a pass while the note was closed, a
  replacement whose delete was taken and its insert refused. Nothing
  is sent into it: an offset counted in text that moved writes the
  person's words into another device's. The read is drawn, and the
  screen says "This note changed while you typed. What you typed last
  could not be placed." with Copy and Dismiss. Copy puts what the
  refused operations inserted on the clipboard, one line per place
  (a run of inserts each starting where the one before it ended,
  counted in scalars), the title's places before the body's: a "!"
  at the end of two rows comes back as "!\n!", not "!!". A deletion
  opens no place and ends none, so a corrected typo comes back with
  the typo; how much a backspace took is the core's to say. A burst
  that only deleted is said in a snack bar, without Copy
the read hands over the view the last resend named:
  a core refusing the view it handed over, which the real one never
  does (it gives no view out twice, ADR-0043 r4). Nothing is sent a
  third time: that is the whole bound, with no timer and no count.
  The read is drawn. Where its text is the text the burst was counted
  in, the note did not move, and the screen says only "What you typed
  last could not be placed.", with Copy and Dismiss as above, or in a
  snack bar without Copy for a burst that only deleted. Where the text
  moved too, it is said as moved
```

```text
SD  a burst refused for a retired view, the note unmoved

 person      shell (field "Oat milk", view 0)          core
  "!" ──▶ Edit(v0, Insert 8 "!") ──────────────────▶ floor 3: refused
  "?" ──▶ Edit(v0, Insert 9 "?") ──────────────────▶ refused
          burst counted in "Oat milk" (body)
  gap     reconcile: Note ─────────────────────────▶ "Oat milk", v3
          equal: view := 3, field untouched ("Oat milk!?")
          Edit(v3, Insert 8 "!") ──────────────────▶ Edited
          Edit(v3, Insert 9 "?") ──────────────────▶ Edited
          Note ────────────────────────────────────▶ "Oat milk!?", v3
          nothing to write
```

What is sent again is only what the keystroke path drew ahead: a value
of the body, the title or a row, and a row's return. A button's act, a
backspace at a row's start (drawn nothing ahead), a caret move, an undo
or a meta write keeps the read and nothing more. A burst holding a
value refused for another reason a read cures (`OffsetOutOfRange`) is
repainted as such a refusal is: its text is in the field and not in the
note, so the field is no longer a burst over what the refused view
counted. A burst holding a value refused for a reason no read cures (a
storage fault, `Internal`) is not read at all: the editor locks, and
the field keeps every keystroke of the burst. A note now in the trash
says the trash's sentence, and a gone note the gone note's.

**A burst whose read lands on a locked or gone editor is not sent.**
The read draws nothing ("A read no second read cures, a write the core
will not store ... locks the editor", below), so the fields keep the
burst, to be copied out.

**The typing stays offered until the person copies or dismisses it.**
Once the field is drawn the offer holds the only copy, so it is a
banner on the app's messenger (`showMaterialBanner`), not a snack bar:
every other sentence in the app removes the current snack bar before
it shows its own (the trash's, a greyed control's reason, the lock's),
and nothing removes a messenger banner but its own Copy and Dismiss.
It stays over the screen beneath once the editor closes, where the copy
the core kept may be. A second offer waits in the messenger's queue
behind the first, each with its own typing. Copy closes its banner only
once the clipboard took the typing; a clipboard that refuses is logged,
and the banner stays to be tried again. Each banner closes once,
whichever button is first: the messenger's `close` asserts its banner
is the current one, and a second close would take the offer queued
behind it.

## The controller paints the region the keyboard is composing

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_body_controller.dart
```

**Overriding `buildTextSpan` drops the framework's composing
underline.** The default `TextEditingController.buildTextSpan` draws
it, and `EditableText` only asks: it passes `withComposing: !readOnly
&& hasFocus`, and the default splits the text at `value.composing` when
that is true and `value.isComposingRangeValid` (valid, normalized, not
past the text's end). A controller that paints its own spans and never
reads `withComposing` draws the word being composed like settled text,
on every keyboard — the region is kept right, as the section above
says, and only its picture is gone. Keep underlines it; so does the
title field here, a plain `TextField`.

So `NoteBodyController.buildTextSpan`, which draws the body and every
checklist row, builds the run spans first and then cuts the ones the
region crosses at its ends, the part inside underlined. Two things the
framework's version would get wrong here:

- **It merges** `TextStyle(decoration: underline)` into the inside
  span, and a merge *replaces* a decoration: a composing word in a
  ticked row would lose its strikethrough for as long as it composes.
  The underline is added instead (`TextDecoration.combine`), to the
  span's own decoration. Every run keeps the base style's decoration,
  whatever marks or heading it carries, and so does the remainder: a
  ticked row composing in an underlined word or a heading line shows
  the strikethrough and the underline on the same characters.
  `styleForRun` sets the decoration after merging the heading, because
  the theme's text styles carry a decoration of none and a merge would
  put it in place of the strike; a run's own underline mark is added
  to the base's decoration in the same way.
- **It draws the text in one style.** Calling `super` for the composing
  case loses every mark.

A word already carrying the underline mark draws one underline while
composing, not two: both sit in the same place. During the one-turn
window where the runs and the text disagree the region is still drawn,
over the text as it stands — it is the field's, not the core's. A
read-only field never draws it: `withComposing` is false there, and the
lock clears the region anyway.

The spell-check path in `EditableTextState.buildTextSpan` bypasses the
controller altogether, marks and region alike. No field here configures
spell check; one that does draws neither.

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

The shell never releases a token; there is no release command by
design. The core keeps one held caret per open note, so each hold
replaces the one before it and an older token answers `NoSuchAnchor`
(`core/doc/architecture/application-api.md`, "The editor session").
The shell only ever resolves its newest, so it meets that refusal only
when a caret move races a reconcile, and then keeps the caret it draws.

**A remote edit can still arrive before the first anchor answers** — on
a note just opened, or with the bridge busy. There is then no token to
spend, and the field carries the offset it is drawing through the one
change `diffTexts` finds between its text and the core's — the carry
the composing region takes, so the caret stays inside a shifted word.
Where that diff reads an ambiguous change on the wrong side of the
caret, the caret slides by it; what the anchor buys is the core's own
answer, in every case after the first one.

## A title insert is drawn as the core will write it

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/title_insert_formatter.dart
    - mobile/lib/notes/editor/note_title_field.dart
    - mobile/lib/core/core_client.dart
```

`TitleInsert` writes something other than it was sent in two cases
(`core/doc/architecture/document.md`, "Title, registers, sets"). It
turns `\r\n`, `\r` and `\n` each into **one space**, so a pasted
paragraph reads as one line. And it stops the title at 999 characters,
Keep's limit: a paste is cut to the room left, and a character typed
into a full title is not added. The answer says neither — it carries no
`automatic` and no cut — so nothing after it would tell the field it
shows text the note does not hold.

So the field asks before it draws. A `TitleInsertFormatter` on the
title's `TextField` takes every value that inserts text, asks the core
what that insert writes (`CoreClient.titleInsertion`, the title's
length in scalars without the replaced range, and the inserted text),
and returns the value with the core's text in place of the keyboard's.
Flutter runs the formatter before the value reaches the controller, so
no frame draws a line break or a character past the limit, and the
insert `_titleReported` sends is already the one the core writes: no
read is asked for it. It is the second question the core answers at
once, on this thread (`core/doc/architecture/bindings.md`, "A call is
synchronous only because it is pure"). The limit and the fold are the
core's; Dart holds neither number nor characters.

```text
SD  a paste of 13 characters into a title of 990

 paste ─▶ formatter: titleInsertion(990, "0123456789abc")
                     = ("012345678", cut)
          value drawn: title + "012345678", caret 999
          onCut ─▶ snackbar "Title is too long"
 _titleReported ─▶ TitleInsert(at: 990, "012345678") ─▶ core: fits
 frame drawn: 999 characters
```

**The caret, the selection and the composing region are carried into
the text drawn**: ahead of the insert unmoved, after it moved by the
difference, inside it held inside what was written. A character typed
into a full title while a word is composing leaves the region on the
word it was, so the framework does not throw on the next frame. A
delete is not asked about: it never takes a title past the limit, and
a title already past it — two devices' typing merged — may always
shrink.

**The toast is the screen's.** The formatter calls `onTooLong` when the
core says it cut, and the screen says "Title is too long", Keep's "Titel
ist zu lang.", through its snackbar: the same words for a paste and a
keystroke, a new one replacing the last. A snackbar is a live region, so
a screen reader reads it.

**A shell that did not ask is cut all the same.** The core cuts what it
is sent, and the view log takes the difference as a change the shell
did not draw, so the next read repairs the field. That is the path when
another device lengthened the title between the question and the
write, and when a burst refused for its view is sent again: no toast
shows for those cuts. Whether a formatter that rewrites a value makes
Gboard restart input is the handset check's to say.

## A return that ends a list is drawn as the core will write it

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/core/core_client.dart
```

A return on a line holding nothing but leading spaces and a list marker
ends the list, as in Keep: the core deletes the spaces and the marker
and inserts no line (`core/doc/architecture/document.md`, "Return"). The
keyboard has already put its `\n` into the field by then, and the frame
after it would draw the marker and an added line the note never holds.
The answer is not `automatic` — making it so would also arm the next
backspace to put the marker back — so nothing after it would say the
two had parted.

Which lines this is the core's rule, and Dart holds no marker
("Where the rules are not", below). So `_bodyReported` asks the core,
for a value that inserted exactly one `\n`, how many characters a
return on that line removes (`CoreClient.removedByReturn`). It is one
of the two questions the core answers at once, on this thread
(`core/doc/architecture/bindings.md`, "A call is synchronous only
because it is pure"). A nonzero answer is written into the field
inside the keyboard's report, line start as the caret, so no frame
draws the keyboard's line:

```text
SD  return on "• " at the end of "• milk\n• "

 key ─▶ field "• milk\n• \n"  ─▶ removedByReturn("• ") = 2
                                 field written "• milk\n", caret 7
                                 SplitLine(at: 9), view 0 ─▶ core:
                                   "• " deleted, no line, view 1
                                 reconcile asked ─▶ read: view 1
 frame drawn: "• milk\n"
```

**The return is still sent as the keyboard made it**, and the core
applies its own rule to it; the shell's answer is only what the field
draws meanwhile. **The reconcile is asked by the shell**, since no flag
says the two parted: the read hands over the view the core moved to,
and draws the core's text should the two ever differ. Until it lands,
an offset is counted in the old view. A character typed at the caret
lands right, because the caret stands where the marker was; one typed
after a caret move past the removed marker in that window lands as
many characters early as the marker had.

Writing the field inside the keyboard's own report sends the new value
back to the input method, as every write does. Whether Gboard restarts
input on it (the suggestion strip flickering, shift lost) is the
handset check's to say.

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
exit goes through one place, and **`CloseNote` is sent by it exactly
once, whatever `dispose` sets**: whether the session was closed is a
flag of its own, never the one that says the screen is finished, which
`dispose` sets while a `leave` may still be reading (the next section).
Whether the way out was the back gesture, the trash, a delete forever,
a restore or a note found gone from the account, the session is closed
once. A `CloseNote` the core does not answer is logged, and the way out
goes on (the section on a way out, below the lock's).

## A new note's pictures are read before it is closed, after the pick answers

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
```

A note this screen made is discarded on the way out — trashed, with
"Empty note discarded" — only when it holds no title, no body and no
picture. Whitespace is no word, in the title or the body, checklist
rows included (a row's box is an attribute, not text): a note of
spaces and newlines is discarded as an empty one is, as the old client
and Keep do. A list marker is text on the line and keeps the note; the
text is judged, never trimmed. So a new note holding only "• ", "- " or
"1. " is kept as a card, as Keep and the old client keep it: a marker
is characters on the line, and calling a line of one marker empty would
need the marker rules, which are the core's, not Dart's (the section on
where the rules are not). A picture is content (`ADR-0034`,
`doc/architecture/records.md`), whatever its delivery: an owed or a
refused-for-space entry keeps the note as a delivered one does. Keep
does the same: a note made from the image entry and holding nothing
else is a note. "Empty note discarded" is said only when the core took
the trash; a refused one — the account closed, a write that failed —
pops the screen and says nothing more, since nothing was discarded.

**A new note never drawn is discarded without a read**: its first read
brought no note, or has not answered yet. Its fields took no input and
no pick starts before the first draw, so nothing on this device put
content into it, and the list makes a new note empty but for the label
of the view it was made in, which is not content. Read on the way out,
a refusal would keep it — a blank card in the list, after "This note
could not be opened." had already said why. One gone from the account
is only closed: there is nothing left to discard.

The words are read off the fields first, and a note whose fields hold
words is kept without a read; **the pictures are read off the core,
after the pick being brought in and every picture operation in flight
have answered (the next section), and before `CloseNote`**, and that
read's title and body are asked again,
trimmed. The fields can show only whitespace while the core holds a
character — a refused delete whose reconcile the leave stopped, or
another device's text not yet drawn — and such a note is kept. The
nearer sources for the pictures, and a later one, each fail or lean on
something else:

```yaml
the last draw (attachments):
  a picture is drawn by the refresh that follows its attach's answer,
  and that refresh draws nothing once the screen is leaving. Back
  pressed mid-attach decides from a note without the picture, and the
  picture goes to the trash as "empty".
a read sent while an attach is out:
  commands are answered in the order they were sent (ADR-0038), and
  BridgeCoreClient hands the read to the core only once the attach
  has answered (core/doc/architecture/bindings.md, "Two `dispatch`
  calls are not ordered by frb"), so the read sees the picture. That
  order is what the decision rests on. The editor also waits for the
  attach's own answer before it reads (_readHoldsNothing), and no
  test shows that wait: the test fakes answer in send order too, so
  none can answer the read before the attach.
a read sent after CloseNote:
  the core answers no read of a note no session holds — Command::Note
  is refused NoteNotOpen (editor.rs read_note, through absorb_unseen).
  Read then, every empty new note would be kept and "Empty note
  discarded" would never show. A fake that answers any read hides it,
  so the shared FakeCoreClient refuses a read of a note no session
  holds (doc/slices/core/core.md).
```

So `leave()`, for a new note with no words, marks the screen as
finishing (nothing is drawn, and no picture is sent but a held pick's),
waits for the held pick and for the future `_picture` leaves while it
is in flight, reads the note with the session still open, and only
then sends `CloseNote` — through the once-only flag of the section
above, so a `dispose` landing during the wait does not suppress it. A
note with words, or one not made here, waits for a held pick the same
way and then sends `CloseNote` and nothing else; with no pick held it
sends `CloseNote` at once.

A read that brings no note keeps it: nothing says the note is empty. A
refusal — the note purged elsewhere, or the session dropped by a
restart (`Command.start`, below) — says nothing more. Any other failure
is logged by its case and the note kept, rather than thrown out of the
`leave()` the pop is waiting on, which would also skip `CloseNote`.

The pop waits with it: back during an attach holds the route until the
attach, one read and `CloseNote` have answered — the same kind of wait
as the `CloseNote` it already awaits.

**A second back during that wait pops at once, and the discard is
still said.** `leave()` answers a second call false at once, so that
back pops; the first call goes on behind the pop and trashes the note
if it is empty. The screen takes its messenger and its route before it
waits, so "Empty note discarded" lands over whatever is underneath;
Keep, as reported, says it however fast back is pressed. It replaces
the sentence on screen, as Keep's snackbars do, rather than queueing
behind it: the messenger is the app's, so a sentence the list said
before the editor opened — a label it could not put on a note made in
a label's view — can still be up, and queued, the discard would show
up to four seconds after the person is back on the list. The first
call's own pop is skipped once its route is no longer current: the
route stays mounted through its exit animation, so `mounted` alone
would let that pop take the list with it ("A note gone from the account
closes the editor", below).

## Back waits for the pick the person made

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_pictures.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
```

**A pick of several pictures is not one operation.** `image_picker`
resizes and re-encodes every picture after the system picker has
closed, and only then answers with the whole list; the pictures are
then attached one after another, each awaited. Back pressed in either
window — the editor on screen and apparently idle, or between two
attaches — would, left alone, close the session under the pick: every
picture not yet sent would meet a closed editor, and the sentence
about them would go with the screen.

So `addPictures` holds the way out for the whole pick, from the ask to
its sentence (`OpenNoteEditor.holdLeaveFor`), and `leave()` with a pick
held marks the screen finishing and waits for it before taking its
usual path. The pictures of that pick still go on while the screen is
finishing; nothing is drawn meanwhile.

**A held way out must not look live.** The route stays up, so without
more the fields would still take a keystroke that `_bodyReported`
drops once the screen is finishing, and the bars would still send a
colour or a label that is never drawn, or a Delete that closes the
session under the rest of the pick. So `leave()` says `finishing` the
moment it begins, and the screen takes nothing more: the keyboard goes,
the fields and rows turn read-only, the formatting strip closes, the
bars' controls and the more sheet are not offered, and a tap on a
picture opens no viewer (a route pushed then is the one the way out
would pop).

Back while the system picker is up goes to the picker, which cancels
with nothing attached. That Keep attaches a pick that has returned in
full before the editor is left is as reported, not verified here.

```text
SD  back during a pick of three, note with words

person  screen      addPictures          OpenNoteEditor          core
  | Add image ──▶  holdLeaveFor(pick) ─▶ picks = {pick}; bar
  |               messenger taken
  |                ◀── [p1, p2, p3]
  |                    attach p1 ──────▶ Edit ──────────────────▶
  | back ──▶ _leave ──────────────────▶ leave(): finishing,
  |                                     waits for picks
  |                    attach p2, p3 ──▶ Edit, Edit ────────────▶
  |                    sentence, if any, via the messenger
  |                    hold ends ───────▶ CloseNote ────────────▶
  |          ◀── pop                    bar gone
```

What follows from it:

- **A bar under the app bar shows while a pick is held**
  (`bringingPicturesIn`), so neither the resize nor a held back reads as
  a frozen screen.
- **No pick starts once the way out has begun**: `holdLeaveFor` answers
  false and nothing is asked of the picker.
- **The sentence goes through the messenger taken before the pick**, so
  it lands on whatever screen is up when the pick answers. A second back
  pops at once (`leave()` answers a second call false); the pick then
  finishes behind the pop and its sentence is said over the list. When
  the pick left a new note empty, "Empty note discarded" replaces the
  pick's sentence (the section above), after one back or two, as the
  trash notice does for Delete below. It does so as soon as the core
  has answered the read, `CloseNote` and the trash that follow the
  pick, so the pick's sentence shows only for as long as those take.
- **A picture the note stopped taking is not a fault.** The note was
  trashed, found gone or its session closed while the pick was out:
  `attachPicture` throws `NoteTakesNoPictures` without sending, and
  `attachPictures` neither counts it nor logs it — the trash or gone
  sentence is the one the person needs, and a picture sentence would
  replace it.
- **The more sheet's Delete waits as back does.** `trashIt` and
  `deleteForever` say `finishing`, wait for a held pick, and only then
  close the session and send `Trash` or `DeleteForever`. Every picture
  that can go on goes on and is trashed with the note, so Undo brings
  it back; the pick's sentence is said first, and "Note moved to
  trash" with its Undo replaces it. Sent at once, the trash would
  close the session under the rest of the pick: the pictures not yet
  sent would go without a word, and a sentence about the one in
  flight could land after the notice and take its Undo away. Keep
  shows no such window: it puts a picked picture on the note at once
  and uploads it behind (as reported, not verified here).
- **A gone note waits for no pick**: it is closed at once, as ever.
- A picker that never answers holds the session open until it does; a
  second back still pops. It holds the trash the same way: back pops,
  and the trash is sent, and its notice said, when the pick answers.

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

The screen must **reopen rather than wedge**: a `NoteNotOpen` sets the
`notOpen` reconcile, which sends `OpenNote` again, re-reads the note and
carries on. Once: a read refused `NoteNotOpen` by the reconcile that
just reopened is not cured by another reopen, and locks the editor as
any refusal of its read does (below). The keystrokes the restart
refused are kept: `NoteNotOpen` before the reopen, `ViewOutOfDate` after
it, since the reopened log starts past every view drawn before, and the
reopen's read sends them again where the note did not move ("Typing
refused for its view is sent again where the note did not move",
above). Any other refused edit a read cures is re-read, with nothing
written — `OffsetOutOfRange`, `NoSuchLine`, `NoSuchGap`, a line-indexed
`ViewOutOfDate` — and a refused `ResolveCaret` leaves the field's caret.
What a re-read cannot answer ends the asking instead: `NoSuchNote`
naming the editor's own note closes the screen, an edit refused for a
reason no read cures locks the editor with no read, and any other
refusal of the read itself locks the editor where it stands.

## A note in the trash is locked by the read that says so

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
```

Whether the note takes edits is read off the note — `Note.trashedAt` —
and nothing opening the editor says it. Two readings of the last note
drawn carry it: `trashed`, and `acceptsEdits` (read, and not trashed).
Every send gate reads `acceptsEdits`; the fields' `readOnly` is its
negation; the trash's bar, the trash's more sheet and the sentence a
tap answers with read `trashed`.

**The stamp is taken in `_show` and nowhere else.** `_show` is where a
reconcile lands, and a reconcile runs only once nothing is in flight
and no keystroke moved the generation during the read — so the lock
follows the last answered keystroke, and nothing new orders it.
`refresh` repaints and leaves the stamp alone, which is why a restore
made here asks for a reconcile rather than counting on it: the
`NoteChanged` it raises is this editor's own.

```yaml
before the first read:  locked, silently — a note opened in the trash
                        must not take a character in the frames before
                        the read says where it is; the bar is greyed and
                        a tap says nothing. A first read that fails says
                        so in place of the note, with Try again, rather
                        than leave the fields empty and locked
a value after the lock: not sent; the field is written back to what the
                        note holds, with no region. The fields are
                        read-only by then, so this is only a value that
                        crossed the lock
a keystroke in flight:  a trash pulled while one is out is drawn once it
                        is answered. A keystroke the core refuses with
                        NoteInTrash, because the note is already
                        trashed, is a refusal a read cures: the
                        reconcile drops it from the field and draws the
                        lock with it
a composition open:     does not hold the lock back, since no write-back
                        waits for one. At the lock every field is put
                        back to the note's text with its region cleared:
                        the keyboard's word ends there. Its letters the
                        core took stay in the trashed note; one it
                        refused is dropped like any refused keystroke
```

The screen follows the flip: live to trashed takes the focus off every
field (the keyboard goes), closes the formatting strip and the `#`
picker, closes every popup over the editor as the lock does (below) —
the colour sheet would cover the sentence, and each later swatch would
be refused `NoteInTrash` in silence — and says "This note was moved to
Trash." once, with Restore. A "Delete note?" still up closes as
dismissed: it would cover that sentence, and ask to trash a note that
is already in the trash. A
note opened in the trash says nothing, and coming back out — a restore
here or anywhere — unlocks silently with the keyboard down until a tap.
A snackbar's Restore restores in place and keeps the editor open; the
more sheet's Restore restores and leaves.

### A locked note's fields turn read-only, not unselectable

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_body_field.dart
    - mobile/lib/notes/editor/note_title_field.dart
    - mobile/lib/notes/editor/widgets/checklist_row.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
```

A note in the trash takes no character, but a long press still
selects its text and the toolbar's Copy still copies it. The same
holds for every lock: the read and write locks (below) say so for
their own cases. Two things keep it, and the code names neither:

```yaml
the fields:  the body, the title and each checklist row's text are
             TextFields with readOnly set and
             enableInteractiveSelection left unset. Flutter's default
             keeps selection on. A field that ties it to readOnly
             takes the selection away, and nothing else changes
the screen:  _takingTaps answers a tap on a locked note with a
             Listener, which never enters the gesture arena, so the
             field's own long press and drag still select
```

`readOnly` alone is what keeps the typing out: a read-only field opens
no connection to the keyboard, and its toolbar offers no Cut or Paste.

**Why the text stays selectable:** a kept copy (ADR-0027) can hold
text found nowhere else, and so can a note locked by a write the core
would not store. Copying it out is the only way to keep it. Google
Keep has neither, and does not let a trashed note's text be selected;
this app differs on purpose (`doc/differences-from-keep.md`).
`test/notes/editor/note_editor_trash_selection_test.dart` selects and
copies in each of the three fields by a long press.

## A note gone from the account closes the editor

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
```

Another device deleting an open note for good reaches this one as a
page of a pass, and the core reports it as a pair rather than as an
event of its own (`take_changed_open_notes` in the core's
`account/notes.rs`): the step that applies the page drops the note's
session and raises `NoteChanged`; every ask after that step is
refused. A read, a keystroke or a caret that reaches the core after it
answers `NoteNotOpen`, whose reconcile sends `OpenNote` — and that
answers `NoSuchNote`. `application_rows.rs` and `application_record.rs`
pin the sequence.

**`NoSuchNote` is a refusal a re-read cannot answer.** Taken as
any other refusal it wants a reconcile, the reconcile reads, the read is
refused, and the loop has no end: the core's actor and the Dart isolate
spin for as long as the screen is open, and a fake answering at once
hangs a test in one `pumpAndSettle`. So a `NoSuchNote` naming this
editor's note — from the first read, a reconcile, a repaint or a button
— marks the editor `gone`, and gone stops every ask: no reconcile runs,
no send gate passes, `refresh` and `readAgain` read nothing. A
`NoSuchNote` naming another note (a label's, a sheet's) says nothing
about this one. Gone is a flag of its own and not the one that says the
screen is finishing, because `leave()` still sends its one `CloseNote`:
it is the screen's one close for its one open. The core has already
dropped the session, its view log and its anchors in the step that
removed the note, so that close answers `Done` and drops nothing more.
Leaving a gone note sends only that — a note this screen made is
not read and not discarded, since there is nothing left to discard.

**The screen closes rather than locking in place.** A trashed note can
be restored from its screen; a purged one leaves nothing to do there.
On gone, the screen takes the messenger and the navigator first — once
its route is off the stack its context reaches neither — ends the
session through `leave()`, pops every route above its own (a sheet, the
delete question, the viewer, whose callbacks name the gone note) and
then its own, and says "This note was deleted forever." over what is
underneath.

**Every other way out stops short of its own pop once that close has
started.** Back, Restore, the trash and delete forever each await the
core and then pop, and the route stays mounted through its exit
animation. A `NoSuchNote` for the reopen queued ahead of their
`CloseNote` lands during that await, the gone close pops the route, and
a second pop from them would take the list with it — a black screen
with nowhere for the sentence to land. So `_leave`, `_trash` and
`_confirmDeleteForever` read the screen's closing flag, not only
`mounted`, before they pop. `_leave` and `_trash` also pop only while
their route is the current one, because back can pop it while they
wait: a second back while `_leave`'s `leave()` is out, any back while
the `Trash` is out.

The editor learns nothing of a copy: where the pass kept
one, its `NoticeRaised` is `SyncRunning`'s, which runs while the editor
is pushed, and the list's banner leads to the review.

**What was typed after the page's step is in neither note.** The copy
is taken in the step that applies the page, from the stored document,
so it holds every keystroke the core took before that step — those
sent while the page was out included, since the core serves them
meanwhile; a keystroke that reaches the core after the step is
refused, a bridge round trip's worth of typing at most — at typing
speed a character or none. Where anything but a caret move was refused
since the note was last drawn, the sentence adds "What you typed last
could not be kept."

That clause is the whole answer, and a true one: nothing carries a
refused keystroke into the copy (ADR-0013, "What the copy keeps is what
the core took"). Rescuing it would move the editor onto another note
for what one round trip holds; the loss is said instead of kept. Google
Keep makes no copy of a note deleted elsewhere at all.

## A read no second read cures, a write the core will not store, or a core that does not answer, locks the editor

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
```

The editor's own read of its note — the first read, the reconcile's
`OpenNote` and `Note`, a repaint's `Note` — can be refused for reasons
nothing it does will change: `Internal` from a record that would not
read, `NoAccount` once the account
closed under the open note (the person's sign-out, the server's drop:
the session's phase gate answers it to every command, and never
`SignedOut`, since the editor's commands touch no server),
`AccountNotOpen`. Asked again, each is refused again at once, and a
refusal that asks for a read loops without a bound: the core's actor and
the Dart isolate spin for as long as the screen is open. **So what a
refusal leads to depends on which ask was refused, not only on the
failure:**

```yaml
a refused act (an edit, undo, a mark, a picture, a meta write):
  NoSuchNote(this) closes (above); NoteNotOpen reopens. A refusal a
  read cures — ViewOutOfDate, OffsetOutOfRange, NoSuchLine, NoSuchGap,
  NoteInTrash, NoSuchNote naming another note — is one read: the field
  shows something the note does not have, and the read decides. The
  account's — NoAccount, AccountNotOpen, SignedOut — is one read too,
  which is refused the same way and locks as a refused read does.
  Anything else locks with no read (the third cause, below), a failure
  the core adds later included. Bounded by what the person does
a refused read (open, the reconcile, refresh):
  NoSuchNote(this) closes; NoteNotOpen reopens, unless the refused read
  was the reopening reconcile's (or open()'s) own; anything else locks.
  A failure the core adds later locks too, without a new arm
a refused caret hold:
  NoSuchNote(this) closes; NoteNotOpen reopens; ViewOutOfDate asks the
  read that hands the view over; anything else asks nothing. Every
  draw holds the caret again, so a hold refused for a reason the read
  does not change (Internal, an offset counted wrong) would loop
  through a read that answers. NoteNotOpen and ViewOutOfDate ask one
  read per view the hold named: a hold refused again at a view a read
  was already asked for asks nothing, logged once at warning by the
  refusal's case. A view number is never given out twice for a note
  while the app runs (ADR-0043), so a read that cures the refusal
  hands over a later view. The same view refused again is a second
  hold sent before that read landed, whose read is already asked, or
  a core that refuses the view it has just handed over, which another
  read would only repeat. Without the anchor the field keeps the caret
  it draws
```

**The lock is a state beside `trashed` and `gone`:** `readRefusal`,
the failure kept so the screen can choose its sentence. While it is set
`acceptsEdits` is false, no reconcile runs — an act refused after it
lands asks nothing — and the fields lose their region and keep what
they show, a character the core never took included: a locked note
still allows selection, so what was lost stays visible to be copied
out, and writing the note back over it would destroy the only copy.
Only `_show`, a read that answered, clears it,
and after the first draw nothing asks for one: back is the way out, and
opening the note again is the retry. It is logged once at warning, by
the failure's case and never its message. No timer, no count: the bound
is that a refused read is never followed by the same read.

**A reconcile read already out when the lock lands draws nothing**,
whichever of the three causes locked it, and neither does one out when
the note is found gone. The read was sent before the lock, but its
`ResolveCaret` is sent only once its `Note` has answered, and commands
are answered in the order they were sent: a pin, a caret move or a
repaint sent meanwhile is answered first, and its answer can be the
lock. Drawing the read then would clear the lock and write the note
over the fields it keeps. So `_reconcileNow` checks the lock and gone
after its reads, before anything else. `open()` is not checked: before
the first draw it is Try again, and its draw is what clears a lock
from the first read.

Any new path that reads the note must send its refusal through
`_readRefused`, not `_afterRefusal`; the acts' path wants a read for
the refusals a read cures, and a read that wants a read is where the
loop comes from.

**The second cause is trouble: a failure that is not a refusal.** The
core not answering (`CoreUnavailable` — after the draw, `Stopped`: the
actor's thread is gone, every later command answers the same, and
nothing in the shell starts it again) or answering what the command
cannot have (`CoreAnsweredOtherwise`, a shell and core out of step,
the same every time). Neither is cured by asking again, which is what
the lock rests on, so every cause locks the same way: `unreadable` is
true while `readRefusal`, `writeRefusal` (the third cause, below)
**or** `trouble` is set, and it is the one predicate `acceptsEdits`,
the reconcile gate, the session's meta writes and the screen read.
`_show` clears all three. Which of the editor's asks lock on trouble
after the draw:

```yaml
locks, the act lost where it carried one:
  a keystroke's or caret move's Edit (a caret move carries nothing);
  the reconcile's OpenNote, Note and ResolveCaret; refresh; readAgain
  (answers null) and labelsMatching (answers none); every button act —
  _operation (checklist, marks, headings), _rewind (undo, redo),
  _changed (pin, archive, colour, labels; answers null) and restore
  (answers not answered). None of them throws: the screen calls them
  unawaited
locks, and still throws:
  a picture's attach or remove — the pick says what did not go on,
  per picture, after the lock has said why, and the rest of the pick
  is not sent; the read after a picture that went on locks as any
  repaint does
locks on CoreUnavailable alone:
  a caret hold. The core is gone for the rest of the process, and an
  editor left editable would send the next keystroke into it and lose
  it; anything else a hold meets carries nothing written and is logged
  once at warning
does not lock, and does not throw:
  the ways out — leave's CloseNote and a new note's discard, the
  trash, delete forever. Logged once at severe, and the screen leaves
  (the next section)
```

The lock by trouble is logged once at severe, with the error, whose
`toString` names cases and never note text; the first trouble is the
one kept. Before the first draw trouble is what it was: "This note
could not be opened." with Try again.

**The third cause is a write the core will not store: an act refused
for a reason no read cures.** The core moves the open session before
it writes the row (`edit_note` in the core's `account/notes.rs`), so an
edit whose write fails — a full disk, a database that will not write,
`B050`'s refusal of an import that would wait on history, a record that
will not decode, all `Internal` — leaves the session holding what the
row lacks. A read answers the session, so it would show the unstored
text as kept, and closing the note drops the session and the text with
it. A cause that sticks refuses every later keystroke the same way. So
any refused act that is not a read's to cure, nor the account's (the
first table), locks the editor at once: `writeRefusal` holds the first
such refusal, **no read is asked**, and the fields keep what they show
— the unstored text too — selectable, with no region. The shell does
not branch on `Internal` by name: the lock is the default arm, so a
failure the core adds later locks too. It is logged once at severe, by
the failure's case and never its message, which is the core's and may
name a record. A reconcile read already out when the lock lands draws
nothing, as for every cause (above); here it would also show the
session's unstored text as kept. A `refresh` after the locking act
repaints the runs and does not clear it. Leaving and opening the note
again is the retry; a fault that has passed by then stores the next write, and what
the session held is lost at the close unless it was copied out.

The screen follows the lock as it follows the trash: the focus goes,
the formatting strip closes, and the sentence is said once — "This
device is no longer signed in, so this note cannot be edited." for
`NoAccount`, `AccountNotOpen` and `SignedOut`, "This note could not be
read, so it cannot be edited." for any other refusal of a read, "This
note could not be saved, so it cannot be edited." for a write the core
would not store, "The app could not reach its own core, so this note
cannot be edited." for trouble (a read's refusal wins over the other
two, and a write's over trouble), with "What you typed last could not
be kept." when an act was lost since the last draw. A
tap on the note or a greyed control says it again. More is greyed
with the rest, since every entry on its sheet would only say the lock:
a tap says the sentence and sends no read for the sheet's heading. A
More tap whose own read for the heading locks the editor opens no
sheet either — the sentence has just been said, and the sheet would
cover it — and neither does one whose read was still out when a lock
from elsewhere landed. The sheet's Delete and Labels still check the
lock themselves; after the first draw no sheet is left to reach them
(below), and before it they are what says the lock.

**The lock closes every popup open over the editor before it says its
sentence.** A sheet, a menu or a question left up would act on a note
the editor refuses — the label sheet writes over the screen's client
(above), past the session's lock — and a modal sheet covers the
snackbar the sentence is said in. So the screen pops the popup routes
above its own, top first, as a tap outside each would: the label and
colour sheets, the more sheet, the checklist menu, "Delete note?" and
the other questions, each answered as dismissed. It stops at the first
route that is not a popup: the picture viewer, a page, stays, since a
locked note's pictures are still looked at and the viewer drops its
Delete by itself. A popup over the viewer — its Delete's question —
closes with the rest. A trash pulled from another device closes them
through the same routine (above). Every meta write through the session
still reads the lock, for a tap already in flight when it lands. **Before the
first draw the lock is not said on its own**: the screen shows "This
note could not be opened." with Try again in place of the note, a
greyed control says nothing, and Try again is the person's retry. Only
the more sheet's Delete and Labels say the lock's sentence then — the
refusal's, or the core's when the first read met trouble — and Delete
sends nothing: no trash window is read and no question is asked. Back
is the way out, and it discards a new note unread (the section on a
new note's pictures). The account being gone
does not close the editor here: the phase leaving `open` pops every
route over the list, the editor with it, whether the person signed out
here or the server dropped the device (`mobile/doc/slices/app/app.md`).

## A way out leaves on its first use, and throws nothing, when the core does not answer

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
```

**Every way out leaves on its first use, whatever the core answers.**
Back, Delete, Delete forever and the more sheet's Restore each send a
command and pop once it has answered. After the first draw a core that
does not answer has stopped: its actor's thread is gone, and no later
command in this process is answered. A way out that threw there would
skip its pop, and the person would press back a second time to leave a
screen that said nothing. So `_asked`, which every way out's command
goes through — `CloseNote`, a new note's discard, the trash, the
delete — answers taken, refused, refused over an unread change or not
answered (`WayOutAnswer`) and
throws nothing. A failure that is not a refusal is logged once at
severe, through its `toString`, and not at all where the lock has
logged one already; a new note's read before its discard is logged
the same way, so a stopped core met by the read and then the
`CloseNote` is one record. Catching around each call in the screen instead
would be four places to forget, and the gone close's and `dispose`'s
`leave()` are not awaited by anyone who could catch.

**A way out does not lock.** The screen is going: the lock's sentence
would show for a frame, then stay up over the screen beneath, about an
editor that is no longer there.

**What the person asked for and did not get is said over the screen
beneath**, through the messenger the screen took before it popped.
Without it, a delete forever that did nothing would look, once the
editor has gone, exactly like one that worked.

```yaml
back:                 nothing more: leaving is what it asked for, and
                      an act lost before it was said by the lock. A new
                      note whose discard got no answer is not said to
                      be discarded
Delete:               "The app could not reach its own core, so the
                      note was not moved to the trash." — no notice, no
                      Undo (the window's read: "The more sheet's
                      Delete asks first")
Delete forever:       "The app could not reach its own core, so the
                      note was not deleted." Refused over a change this
                      device cannot read yet (`NoteHasUnreadChange`,
                      the answer `unreadChange`): "Not deleted: another
                      device changed this note, and this device cannot
                      read that change yet.", the trash's own sentence
                      (notes-list.md)
the more sheet's Restore:
                      "The app could not reach its own core, so the
                      note was not restored." It goes through the
                      button acts' path, which locks and says the
                      lock's sentence first; the sentence beneath
                      replaces it. A Restore not sent because the core
                      had stopped before it is said the same. One the
                      core took is restored, though the read after it
                      met a stopped core: `restore` answers the
                      `Restore`, not the read
a refused act:        leaves, nothing new said
the gone close:       its own sentence; its CloseNote with no answer is
                      logged
```

## A kept copy says so under its title, and opens its note

While a copy's notice stands on this device, the core's `Note` carries
`copyNotice` (ADR-0027), and the editor draws one line under the title
(`widgets/copy_notice_line.dart`): what happened, in words true of the
cause, and `Open the note` at its end while `copyNotice.noteId` is set.
A copy kept because the note was deleted elsewhere has no note to open,
and neither has a copy whose note was deleted for good since. The words
are the editor's own, not the review's: the editor may not reach
`sync/`.

`Open the note` pushes the note's editor over the copy's, so back
returns to the copy. It does not open the review, which is `sync/`'s;
reading the note is the half of the review the editor had no way to.
On the way back the copy is read again with `refresh`, writing no
value, because what was done to the note there — a delete forever, say
— moves the line and raises nothing this editor hears.

**The line is drawn on a locked note too**, a trashed copy included,
and its button stays live: reading the other note writes neither. A tap
on the line is kept from the lock's `Listener`, as a tap on the collage
is, so it opens the note rather than saying why the copy takes no edit.

The line follows the core's answer. Every outcome of the review ends the
notice, and `AcknowledgeNotice` raises a `NoteChanged` for the copy
where an editor holds it open, so an open copy loses its line with the
read that follows.

## The more sheet says when the note was last edited, or trashed

The sheet is headed as the old client's was: "Edited 3 hours ago" on a
live note, from `Note.updatedAt`, and "Deleted 2 days ago" on a trashed
one, from `Note.trashedAt` — in the trash, how long the note has been
there is the stamp with something to say. At most one heading, the one
the branch `trashed` selects; none while that stamp is missing, so a
note never edited is not said to have been edited just now, and none
before the first read. Both stamps are Unix seconds, read as times
through `updatedTime` and `trashedTime` (`lib/core/core_times.dart`),
and the words are `relativeTime` (`lib/shared/relative_time.dart`),
which sync's "Last synced …" says too, so the sheet and the sync screen
say time the same way.

The stamps are read from the core each time the sheet opens, not taken
off the last note drawn: a keystroke the core took as asked re-reads
nothing, so the drawn note can be hours older than the edit just typed,
and a new note would still have none. The branch is still the drawn
note's, as the lock is. A read the core refuses locks nothing and heads
the sheet from the drawn note; a read that locks the editor opens no
sheet (above), and on a note already locked the read is not sent. The
heading is worked out against the screen's clock when the sheet opens
and not redrawn while it is up.

## The more sheet's Delete asks first

A live note's Delete asks the list's question before anything is sent:
"Delete note?", and that the note leaves every device after the
trash's seven days, the number `TrashWindow` answers. Delete there trashes
and leaves; Cancel, or a tap outside, stays. It is one function,
`confirmTrashNotes`, so the editor and the list's batch trash say the
same words; it lives in the editor because the list already reaches the
editor and the editor never reaches the list.

**Then the screen beneath says "Note moved to trash", with Undo**, as
Keep's list does after its editor's Delete. Keep asks nothing first;
this shell still asks, because the note leaves every device at once and
a snackbar's Undo is gone in seconds, and the list's batch trash asks
too — the two trashes agree. The editor says the notice itself, over
the messenger it took before the pop, so it lands on whatever pushed it:
the list, or the sync screen's "Open note". The Undo is a `Restore` on
the note's id, built from the core and the id alone — the session is
closed and the screen disposed by the time it is pressed — and it
reaches every device like any restore.

```yaml
Undo:                       Restore; a restored note is back where it
                            was, and nothing more is said
Undo on a note deleted forever meanwhile:
                            NoSuchNote; "This note was deleted forever."
Undo after the account closed under this device:
                            NoAccount or AccountNotOpen; the list's
                            "This device is no longer signed in to
                            the account."
Undo refused otherwise:     "That note could not be restored. It is
                            still in the trash." — no "Try again":
                            the Undo cannot be pressed twice
Undo with no answer:        the editor's "The app could not reach its
                            own core. Try again."
a Trash the core refused:   the editor leaves, and offers nothing to
                            undo
a Trash with no answer:     the editor leaves, and the screen beneath
                            says "The app could not reach its own
                            core, so the note was not moved to the
                            trash.", with nothing to undo
a gone close popped first:  its own "This note was deleted forever.",
                            and no notice
back pressed while the Trash is out:
                            back pops the editor; the trash pops
                            nothing more, since its route is no longer
                            the current one, and the notice follows
                            the taken trash all the same
a pick out when Delete is answered:
                            the editor locks and waits for the pick,
                            then closes and trashes; the pick's
                            sentence comes first and the notice
                            replaces it ("Back waits for the pick the
                            person made", above)
a sign-out's pop while the Trash is out:
                            cannot happen. The phase leaving open,
                            and the account screen's popUntil(isFirst)
                            after its SignOut answers, can close an
                            editor opened while the sign-out ran (back
                            during it is not stopped). But the core
                            runs SignOut to its end before it takes
                            another command (session.rs: SignOut does
                            not park), so the TrashWindow Delete asks
                            first waits behind it, and no Trash is out
                            when the pop comes
the server's drop while the Trash is out:
                            the phase leaving open pops the editor,
                            and the core answers the Trash NoAccount
                            during the exit animation; the trash pops
                            nothing more, since its route is no longer
                            the current one, and offers nothing to
                            undo. Delete forever leaves the same way
dismissal:                  the list's rules — it replaces whatever is
                            up, persist: false so it goes by itself
```

```yaml
the window's read refused:  nothing asked, nothing sent; the list's
                            sentence, "The trash could not be read.
                            Try again."
the window's read with no answer:
                            nothing asked, nothing sent, and the editor
                            stays, since nothing was asked of the note
                            yet; "The app could not reach its own
                            core, so the note was not moved to the
                            trash." — no "Try again": nothing in the
                            app starts a stopped core again. Logged at
                            severe, by the screen
trashed elsewhere while it asks:
                            Delete sends nothing and the editor stays,
                            locked — the lock has said so, with
                            Restore, and leaving would drop the person
                            out of a note they may want back
a trashed note's sheet:     Restore and Delete forever, neither of which
                            asks this question
```

## The note's colour

The whole screen wears the note's colour, as Keep's editor does and as
`ADR-0033` settles: `NotePalette.paintOf(colour, brightness)` picks, from
the `NoteColour` the core read, the fill and the control's fill for the
brightness the screen draws in. It is resolved once per draw and handed
to everything that paints, so the body, both bars and the row in the
hand cannot disagree about it. The core decides the fills: one of the
eleven paints Keep's value for the brightness; any other `#RRGGBB` keeps
its hue and saturation and moves its lightness only as far as
`onSurface` on a control over it needs to clear 4.5:1, from the colour
as sent in light and from 0.20 in dark; any other text paints as
Default.

```yaml
                 Default or unreadable        a coloured note
scaffold         the scheme's surface         paint.surface
app bar          the scheme's                 paints nothing
bottom strip     paints nothing               paints nothing
pills, circles   surfaceContainerHighest      paint.control
 their icon       onSurfaceVariant (the SDK's) onSurface
 greyed           onSurface at 38%, no fill    onSurface at 38%, no fill
picture tile     surfaceContainerHighest,     paint.control,
 waiting/broken   glyph onSurfaceVariant       glyph onSurface
label chips      no fill                      no fill
quiet readers    onSurfaceVariant             onSurface
 checklist menu   the icon theme's             onSurface
 greyed           onSurface at 38%             onSurface at 38%
ticked row       words onSurface, box         onSurface, both at 0.65
                 onSurfaceVariant, at 0.65
row in the hand  the scaffold's ground        the fill
sheets           the app's surface            the app's surface
```

There is room over a coloured note for **one** visible rung, and it is
the controls': the core's control step is the largest that keeps
`onSurface` on it clear of 4.5:1 over all eleven swatches in both
brightnesses, and any other colour is moved until it clears it too
(the tests in `core/crates/keepclone-core/src/colour.rs`), so
a bar that took a tone as well would leave a control nothing to stand
out with. A picture tile that is not drawn yet stands on the same rung
([A tile, and what it shows](pictures.md#a-tile-and-what-it-shows)):
it sits on the note directly,
stacks no third surface, and is a control here, since a tap opens the
viewer. No scoped `Theme` carries the colour: it would reach the
sheets opened from the screen too, and the palette's swatches would sit
on the colour they are compared against. The sheets — Colour, Add,
More, the label sheet — stay on the app's surface.

The pills and circles draw their icon in that `onSurface` on a
coloured note, the pair the rung is sized for; the SDK's own
`onSurfaceVariant` reaches only 3.45:1 there (Fog, dark). Each picks
it from its `surface` alone, as a foreground colour that applies only
while enabled, so a greyed control keeps the SDK's faded ink: an
inactive control owes no contrast (WCAG 1.4.11). Default keeps
Material's own pair, `onSurfaceVariant` on `surfaceContainerHighest`.

The quiet readers draw that same `onSurface` on a coloured note: the
box, the handle, the `X`, `+ List item`, the checked section's arrow
and count, a kept copy's line, the checklist menu, the title's clear
control, and the formatting strip's marks while off and its Close.
The fill is sized for `onSurface` and no fainter ink, so
`onSurfaceVariant` falls short on it: 3.94:1 as text on Fog in dark,
4.46:1 on Peach in light, and 2.72:1 as an icon on an imported colour
moved to the bound in light, where text owes 4.5:1 and an icon 3:1.
Each widget takes the fill as `surface` and picks its ink from it, as
the pills do; a button takes it as an enabled-only foreground, so the
checklist menu greyed on a note that refuses edits keeps the SDK's
faded ink. On Default each keeps its own ink.

A ticked row is the exception. Its words and box stay at
`ChecklistColumns.tickedOpacity` on every note, over `onSurface` on a
coloured one: Keep greys a ticked item, and that grey is a chosen
exception although the words fall to 3.16:1 on Fog in dark, and words
and box to 2.92:1 on a moved imported colour in light (ADR-0033 r10).
No dim that stays visible clears 4.5:1 on those, and the fill does not
move for it. The greyed parent above ticked children keeps Material's
0.38: it is an inactive copy of a line drawn live above it.

`Colour` opens the palette sheet (`lib/notes/colour/`) over this one
note with its colour ticked. Each pick is one `SetColour`, sent as it
is made, and the sheet stays up, as the batch bar's does; Default sends
it with no colour, which clears the register. The screen paints the
colour the read after the write answers, never the swatch tapped, and
a remote `NoteChanged` re-reads it like any other field; the sheet
moves its own tick and does not follow a remote change while it is up.
A trashed note greys `Colour` with the writing controls, and the core
refuses a `SetColour` on it all the same. The editor never closes the
sheet on a pick's answer, as the batch bar does on a refused run: a
refused `SetColour` ends in the lock, the trash or the note gone, and
each of those closes every popup over the editor before it speaks.

### A chip paints the canvas colour, and no chip property reaches it

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/widgets/note_label_chips.dart
```

`RawChip` wraps itself in a `Material` of the canvas type with no
colour of its own, and such a `Material` paints `ThemeData.canvasColor`
— the scheme's surface under Material 3. A chip's `backgroundColor`
reaches only the `Ink` inside it. So on a coloured note a chip with a
transparent `backgroundColor` is still a surface-coloured blob, and the
one lever is `canvasColor`, taken away for the strip by a `Theme` around
it. It costs nothing on Default, where what the chips stop painting is
the surface behind them. `frontend/`'s `chipsWithoutAFill` is the same
answer.

## The markup strip's marks are the core's answer, asked while it is shown

Every control but Clear formatting draws whether it is on, with one
fill, as Keep draws them. The heading is read off the note the core
hands over. **Bold, italic and underline are asked of the core**
(`Command.marksOn`), never read off the runs here: under a *caret* a
mark can be the session's **pending toggle** — pressed, nothing typed
yet — which only the core's session knows, and what a caret inherits
from the text around it is the document's rule.

```yaml
asked:     the selection the strip acts on (`_bodySelection`: the one
           field's, or the caret's row's with its line start added), in
           scalars, start first, with the view the field shows
when:      once as the strip opens, then at every caret hold — a
           keystroke, a caret move, a row taking the focus, and the
           draw after an undo, a redo or another device's edit — and
           after every press of the strip
only while the strip is shown: typing with it closed sends no
           message more than it did; with it open each keystroke costs
           one more read
never awaited: the keystroke goes on without the answer
newest:    a counter, as the caret holds have; an older ask's answer
           landing after a newer one is not drawn
failure:   CoreUnavailable locks, as every ask does. Anything else draws
           all three off, which claims nothing, is logged once, and asks
           for no read: a read does not cure an offset counted wrong,
           and the draw after it would ask again
```

The answer rides on a command of its own rather than on the edit's
answer: an edit is sent without the selection, a caret move is a
`CaretMoved` with no position, and another device's edit reaches the
screen as a read with no edit answered at all.

## Checklist mode

Showing checkboxes is a register on the note, and the body is drawn from
it: `Note.showsCheckboxes` false is the one field, true is the rows. The
same `Note` is both, and switching is `ShowCheckboxes` from the add
sheet's `Checkboxes` row or `HideCheckboxes` from the menu beside the
title — which asks `Delete checked items?` first while anything is
ticked, because asking is the shell's (`document.md`, "Checkboxes").

```text
SC  the body while the boxes show — every row is the answer's

  ⠿ ☐ tent                        unchecked_rows, in the checklist's
  ⠿ ☐ food                  [x]   order: handle, box, field, and the X
      ⠿ ☐ salt                    on the row the caret is in
    + List item                   drawn, never a line
  ───────────────────────────
  ⌄ 1 checked item                drawn; tapping folds (view state)
    ☐ food        (greyed)        a context row: no field, no handle
      ☑ bread                     checked_rows; no handle
```

```yaml
the rows:     Note.uncheckedRows then Note.checkedRows, drawn in the order
              they come, each naming its line in Note.lines, its id, the
              flat row it hangs under and whether it is a context row
              (`core/doc/architecture/application-api.md`, "The checklist
              is answered, not derived")
a field:      one per row that is not a context row, keyed by the row's
              id, held by OpenNoteEditor.rows and never by the widget;
              the row's element is keyed by the same id
typing:       the body's input layer unchanged — diffTexts, then
              bodyOperations with the line's start in scalars as
              baseScalars (input/line_starts.dart)
every other   SetChecked, UncheckAll, DeleteCheckedItems, AppendItem,
  control:    Indent, Outdent, Drag, DeleteLine: one operation each, sent
              once, then the note is read back and drawn
the fold:     the checked section's, in the widget's state: not written,
              not synced, not undoable, open whenever the note opens and
              whenever the section comes back after emptying
the drag:     a value (drag/checklist_drag.dart) over the rows measured
              when it starts; one Drag { line, gap } on the drop, nothing
              on a drop into the row's own gaps, and past half a step
              sideways one Indent or Outdent. A screen reader gets Move
              up, Move down, Indent and Outdent on the handle, each only
              where it can be taken
drawn:        the row in the hand in the route's overlay, the screen's
              full width, on the note's ground with a drop shadow (a
              faint halo in dark); a family folded into its head once
              the drag runs vertically; the rows making room sliding for
              180 ms; the note scrolled under a finger held at an edge;
              the caret's handles and menu hidden at the lift, since
              they sit in the overlay above the route, over the row
the X:        never drawn by the drag — none on any row while it runs
              vertically; sideways, the row in the hand keeps the X it
              had when taken, in its own column, and no other row has one
the drop:     drawn in its gap, at its level, until the note drawn after
              the send replaces it; nothing lifts meanwhile
```

```text
SD  a drop, held until the answer

finger      body                    editor              core
  │ up        │                        │                   │
  ├──────────►│ held: row in its gap   │                   │
  │           ├── drag(line, gap) ────►├── Edit ──────────►│
  │           │                        │◄─ Edited ─────────┤
  │           │◄─ send completes ──────┤  note unchanged:  │
  │           │   wait for the next    ├── Note (reconcile)►│
  │           │                        │◄─ note ───────────┤
  │           │◄─ build: a new note ───┤                   │
  │           │   let go; draw it      │                   │
```

### A gesture names the view it began in

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_checklist_body.dart
    - mobile/lib/notes/editor/open_note_editor.dart
```

A drag reads its line and its gap off the rows drawn when it was
lifted, and the finger can stay down while another device's edit is
read in and the rows are drawn again (a pass runs while the app is open).
Sent with the view shown at the drop, the core would take the old
numbers as current and move whatever row now stands there. So the drop,
and a sideways release, name the view the drag was lifted in
(`OpenNoteEditor.shownView`, read at the lift): a body changed since
then is `ViewOutOfDate`, the note is read again and the drag is lost
(V9), which is the honest outcome. A change to the title alone moves no
row, and the drop goes through. A handle's semantic actions name the view their
row was built from, for the same reason.

**The view does not cover this device's own return.** A return typed
above a row moves every line below it at once, and the core counts that
split as the shell's own, so the view stays current and a move naming
the answer's line would be taken — and would move the row now standing
there. So no drag is lifted and no semantic move is sent while any row
stands on another line than the answer named it by
(`ChecklistFields.inStep`); the next answer, one round trip away, puts
them back in step.

### A drag lifted over rows that change ends as a cancel

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_checklist_body.dart
```

The drag measured the rows it was lifted over, by index: their boxes,
which one is in the hand, which rows fold into it. An answer drawn
mid-drag that adds, removes, reorders or re-nests an unchecked row —
another device's edit, read while the finger is down — leaves those
indices naming other rows, and the drag would paint one row's shift, or
its fold, on another. So the body keeps the unchecked rows' (id, parent)
from the lift, and the build that draws other ones lets the drag go:
nothing is sent, the row goes back to the column, and the finger that is
still down moves nothing. The drop would have been refused anyway, its
view having moved (V9). An answer that changes only a row's words keeps
the drag, whose drop is then refused as the section above says.

**A held drop is let go the same way.** Nothing is read while the drop
is in flight, but a note read just before it reached the core can be
drawn after the release, and that note may carry another device's line
above. The held picture is measured by index too, so it would paint the
row in the hand over another row for a round trip. Letting it go draws
the row at its old place for that round trip instead, the flicker the
hold exists to avoid, and only in this race: a note whose rows are the
lift's keeps the hold.

### A return and a backspace at a row's start are read from the key

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/checklist_fields.dart
```

**A field with nothing before its caret reports no value for a
backspace** — there is nothing to delete, so the platform says nothing
at all (`U009`). A row would never join its line into the one above. So
each row's `FocusNode` carries an `onKeyEvent` that reads a backspace
with the caret collapsed at 0 and sends `JoinWithPrevious { line }`, and
a return with the caret collapsed and sends `SplitLine`. Both answer
`handled`, so neither reaches the field.

A return can still arrive as text — a soft keyboard committing `\n` into
a multiline field is the ordinary case — and then it goes down the body's
path: `bodyOperations` makes the `\n` a `SplitLine`. The two paths send
the same operation, and neither decides what the return *does*: whether
the new row is ticked, where it is placed and where the caret lands are
the core's, and the rows are read back after it.

### A row's line moves before the core answers

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/checklist_fields.dart
```

**`RowField.line` is the row's line in `_shown`, not in the last note.**
A return typed into a row puts a `\n` into `_shown` at once — as the one
field would — and every row below it is now one line further down,
before the answer that redraws them has come back. A row that kept its
old index would compute its line start one line too early and send its
next character into somebody else's item. So `ChecklistFields.shiftAfter`
moves every row below a line break the moment it is accepted. The
fields are keyed by the row's id and not by the line, so only
`RowField.line` moves: the rows on screen, still the answer's, look
their fields up by id (`ChecklistFields.drawing`), and each keeps its
own.

A **join is not drawn ahead**, and the asymmetry is deliberate. What a
backspace at a row's start does is the core's to say — a join onto the
item above in the checklist's order, a cut onto an item elsewhere in the
text, an outdent, nothing on a ticked row — so no index moves until the
answer. The core counts everything `JoinWithPrevious` wrote as a change
this shell did not see (its offsets describe nothing), so a character
typed in between is rebased through it, and any line-indexed operation in
that window is refused and reconciled.

### The caret after a checklist operation is the core's answer

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
```

A return makes a row that has no field yet, a join moves the caret into
the row above, `AppendItem` makes an item somewhere the shell cannot
compute. **`Reply.edited` carries `caret`** — where the operation put
it, in scalars of the body as it now stands. The core answers one to
every insert and delete as well, so which answers count is the shell's
to say: a return, a join, a row value that brought a line break, every
operation a button sends through `_operation`, and a picture put on or
taken off through `_picture`. While the rows are drawn every answer sets
`_answeredCaret`, null included — to the caret when the operation is
one of those, to null when it is not: the client answers in the order
it was asked (`BridgeCoreClient`, one command at a time), so
the last answer read is the newest operation's, and a caret an older
one decided is one the person has typed away from since. The write-back
after it places that caret in the row whose line holds it and gives
that row the focus; an anchor carried across somebody else's edit
moves the caret but takes the focus only from another row, so a remote
edit never raises the keyboard.

**The answer's caret is drawn through its token.** The note read back is
a round trip after the answer, and another device's edit can land in
between: a line added above moves the new row down, and the bare offset
would then sit inside the item above. So `Reply.edited` also carries
`anchorId`, a marker the core holds at that caret, and `_answered` keeps
it beside `_answeredCaret` by the same rule. The reconcile resolves it
and draws where it stands; only where there is no token, or the core
refuses it, is the bare offset drawn. It is never held again with
`HoldCaret` against `_view`: the answer already counts what the core
absorbed before the operation, and the hold would move it by that a
second time (`core/doc/architecture/application-api.md`, "The caret an
edit answers is counted in the document, not in the view the edit
named").

The `X` is the one operation that answers no caret. The shell holds an
anchor where Keep puts it — the end of the row drawn above, or the start
of the row that is first once this one and the rows drawn under it are
gone — before sending `DeleteLine`, and the core carries it through the
delete like any other edit (V7).

### A typed character's answer carries a caret the row already has

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/open_note_editor.dart
```

The core answers `caret = at + len` to every `InsertText` and the
span's start to every delete, whether or not the shell needs it. Kept
in `_answeredCaret`, a typed character's caret sits there until the
next reconcile, and when nothing else asks for one that reconcile is
another device's edit. It wins over the anchor (`answered ?? caret`)
and is drawn as a caret an operation decided, which takes the focus —
but it counts the body from before the remote edit. A line added above
the row puts the caret short by that line's length, one removed above
puts it past the row's end, into the row below, which takes the focus
and the keyboard. So `_sendEdit` is told whether the operation decides
the caret (`decidesCaret`), and a row value with no line break does
not: its field already holds the caret, and the anchor held after it
is what carries it across the remote edit. The fake cores of the
editor tests that run checklists (`note_checklist_body_test`,
`checklist_editor_test`, `open_note_editor_test`,
`note_editor_hashtag_test`) answer the core's caret to an insert, a
delete, a backspace, a forward delete and a return by default, counted
in scalars (`answeredCaret`,
`mobile/test/notes/editor/answered_caret.dart`), so a test that types
and then reconciles sees this. A test sets `caretFor` only for the
operations it is about, and ends in `answeredCaret` for the rest. The
editor fakes that run text notes only answer no caret: the shell reads
none there.

### A drag measures the row, not the field

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_checklist_body.dart
    - mobile/lib/notes/editor/drag/checklist_drag.dart
```

A row stands in at least 48dp and its field is one 20dp line inside it.
Aimed with the fields, the gaps are half their true pitch apart and the
drop target runs away from the finger at twice its speed — the
regression `frontend/` hit (`frontend/doc/architecture/editor-screen.md`).
So each row's whole subtree carries a `GlobalKey`, the drag measures
those boxes once when it starts, and the rows are then only painted
aside (`Transform.translate`): the layout does not move under the drag,
so what it measured stays true until the drop. The scroll since the
lift is added back to the aim, so a note scrolled under a held finger
re-aims as a moving finger does. `ReorderableListView` cannot hold the
checked section, the context rows or `List item` (V13).

### The handle asks for no slop, or a note that scrolls keeps the drag

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/drag/dragging_row.dart
```

An immediate recognizer still waits for its slop before it claims the
pointer, and a `RawGestureDetector` hands its recognizers no gesture
settings, so the handle asks for `kTouchSlop` — 18 pixels. The note's
scroll view reads the device's settings, 8 pixels on Android, and wins
the arena ten pixels first: every vertical drag on a note long enough to
scroll moves the note instead. A note that fits installs no scroll
recognizer, which is why a short checklist drags and a long one does
not. `RowHandle` sets `touchSlop: 0` on its recognizer. A test only sees
this with the view's slop set below 18: at the default both ask for the
same distance and the handle, first in the arena, wins anyway.

### A family is folded in paint, never in layout

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/drag/checklist_drag.dart
    - mobile/lib/notes/editor/note_checklist_body.dart
```

Keep carries a parent alone. Folded in layout, the note would shorten
by the family's height the moment the drag turned vertical, and a note
scrolled to its end would slide out from under the finger holding it.
So the rows under the head keep their slots and draw nothing
(`Visibility` keeping size, state and focus — one of them may hold the
caret), and every row below them, `List item` and the checked section
with them, is drawn up by their height (`foldedHeight`). The aim reads
the rows where the fold draws them, and the gap is the head's height.

### The row in the hand is the row itself, in the overlay

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/drag/dragging_row.dart
    - mobile/lib/notes/editor/note_checklist_body.dart
```

Translated in place inside the column, the lifted row paints before
every row after it, so dragged down it passes *under* them. It cannot
be copied into an overlay either: its subtree holds the field, the focus
node and the recognizer that is moving it, under one `GlobalKey`. An
`OverlayPortal` keeps the element where it is — the focus tree, the
theme and `Scrollable.of` still resolve — and paints its render object
in the route's overlay, above the rows, across the screen's full width.
The column keeps a box of the row's height in its slot. One portal
controller is made per drag and shown before the portal is built, so
nothing is shown or hidden from inside a build: the portal goes when
the row stops being in the hand.

The overlay is outside the `Scaffold` that wears the note's colour, so
nothing the lifted row could look up there knows it: the screen hands
the fill down through `NoteChecklistBody` and `DraggingRow` to
`RowInHand`, and only Default falls back to the theme's ground.

### A drop is held until the note drawn after the send

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_checklist_body.dart
```

The rows are drawn from the last answer, and a `Drag`, `Indent` or
`Outdent` completes before the reconcile reads the note it made. Let go
at the release, the row snaps back to its old place for one round trip
and then jumps. So the drag's last picture — the row in its gap, one
step in or out for a sideways drop — is kept, and let go in the build
that draws the first note after the send completes, whatever that note
says: the shell shows its request and never predicts the answer. The
editor reads the note after every such send, so that note comes. A note
drawn while the send was in flight does not let it go: nothing is read
while an edit is in flight, so that one was read before the drop reached
the core — another device's edit, or a return's answer — and still has
the row at its old place. The one exception is such a note whose
unchecked rows are not the ones the drag was lifted over: it lets go
("A drag lifted over rows that change ends as a cancel", above). A send
that throws lets it go at once, and a
note that stops taking edits ends the drag in that build — its handles
are gone, and the recognizer they held never reports the end.

### A row that goes is disposed a change later

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/checklist_fields.dart
```

The editor owns every row's controller and focus node, and the answer
that drops a row arrives before the frame that stops drawing it. Disposed
there, the `TextField` still holding it throws when it lets go on the
next build. So a row the answer no longer names is **retired**, and
disposed on the next change of rows or with the editor, by which time
nothing draws it.

### A row is kept by its id, and its composition through its own text

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/checklist_fields.dart
    - mobile/lib/notes/editor/note_checklist_body.dart
    - mobile/lib/notes/editor/open_note_editor.dart
    - mobile/lib/notes/editor/input/composing_region.dart
```

**Keyed by line, a row's field and element belong to whatever row
stands on that line.** A line added or removed above a focused row —
another device's edit, an undo — moves its line, and a field kept by
line is handed to the neighbour: the `EditableText` gets another
controller, Android restarts the input method and the word being
composed is lost. So `ChecklistFields` keeps each field by
`ChecklistRow.id`, the row's identity in the core
(`core/doc/architecture/application-api.md`, "A row is drawn by its
id"), and the body keys the row's `GlobalKey`, its `DraggingRow` and a
context row by the same id. A kept field stands on the line the answer
names.

The rule above, taken per row: each field keeps its own region, carried
through **the row's own text** as the title's is (`carriedRegion`), so a
row written while another composes leaves that one's region as it was,
a line added or removed above leaves it on its word, and an edit inside
the row moves or clears it as it would in the one field.

The caret goes with it the way the one field's does: `_acceptRow` holds
an anchor at the caret, in the body, after every value, and the
reconcile after another device's edit resolves it, so a line added or
removed above leaves the caret on its character. `_writeRow` leaves a
row whose text did not change as it is, caret included; `_placeCaret`
then puts the resolved caret in the row whose line holds it, which is
the composing row itself. No answered caret stands in the way, because
a value with no line break decides none ("A typed character's answer
carries a caret the row already has", above).

A return and a join are the two edits where the focus still changes
field, because the core's key goes with the upper line's attributes: a
return inside a row leaves the id on the head and the caret moves to
the tail, a new row; a backspace at a row's start joins it onto the
row above, whose id the joined line keeps, and the caret moves into
that row's field. Both come from this device's own key at the seam,
where a return commits the open word and a backspace at a row's start
has nothing before the caret to compose; another device's edit never
moves the focus this way. The id cannot follow the lower line instead:
the joined line takes the upper line's key and place in the order
(`core/doc/architecture/document.md`), and the id is that key.

**What stays keyed by line** is what is a position and not an identity:
`RowField.line` and the caret arithmetic over `_shown`, every
operation's line and gap, the drag's measured rows and gaps, and
`ChecklistFields.inStep`. Nothing sends an id to the core.

An indent, an outdent or a sideways drop changes no row's text, so no
field is written at all: the reconcile takes the note, the rows are
drawn at their new level, and the composing row is not touched.

## The `#` picker decides no name's sameness

A `#` opening a word in the body, or in a checklist row, offers
`Create "<typed>"` first, for every token, and under it the labels the core's `LabelsMatching`
answers for the token: the active ones whose name contains it, case,
accents and `ß` ignored by `name_order`'s fold, so `#zurich` offers
"Zürich". That is a search and nothing more; whether `work` is the name
`Work` already has is the core's to answer, by the document crate's
fold (`ß` as `ss`, case folded, accents kept), and a lower-casing here
would offer or hide the row by another rule.

```yaml
read from: the field holding the focus, at its collapsed caret: the
           body's, or on a checklist the focused row's, ticked or not;
           a greyed context row has no field and offers nothing
asked:     each time the token under the caret changes, the body
           taking the focus back and the focus moving to another row
           included; nothing before a `#` is under the caret, and a
           bare `#` asks for every label
re-asked:  on each `LabelsChanged` — a pass, the labels screen, this
           picker's own create — about the token under the caret now;
           with none there, nothing is asked and the token asked is
           forgotten, so the next `#` on it asks afresh. The screen
           hears the event, not the session: the picker's state is the
           screen's
drawn:     the answer as given, in its order, under the Create row,
           which is drawn from the token alone and waits for nothing
while out: the rows last drawn stay; an answer a later ask overtook
           is dropped, so an older token's rows never land on a newer
refused:   no rows, Create still offered; no answer locks the editor
           as every read does
```

```yaml
Create, taken:               the label goes on the note, the token off
Create, LabelNameInUse:      the label_id it carries goes on the note,
                             the token off — as the old client's
                             idForName ended every create on a label
a pick:                      AddLabel; the token off once it is taken
any other refusal:           one sentence, labels.md's words; the
                             token stays where it was typed
no answer:                   "The app could not reach its own core.
                             Try again."; the token stays
any create answer:           the core is asked again about the token
                             under the caret now
locked while a create was out: no AddLabel; the token stays, and the
                             lock's own sentence is the one said
```

The token comes off only after the core took the label, so a refusal
has nothing to put back; it comes off only if the field it was typed in
still spells it where it was. A create is out for a round trip, and
another device's edit can move the token meanwhile: the offset the tap
saw then names other text, which a delete by offset alone would take
instead. A row is found again by its id, never by its line or by the
field the tap saw: the row may have moved, been redrawn or been
deleted, and a deleted row takes nothing off any other. The token
comes off through the field's controller, so a row's delete reaches
the core down the row's keystroke path, as a backspace there would.

### The picker stands under the line being typed

As in Keep, the list opens right under the line the `#token` is on,
in the body and in a checklist row, ticked or not, and moves with
that line.

```yaml
where:     its top 4 dp under the caret's line; its left at the `#`,
           held inside the note's 16 dp margin; at most 280 by 220
the side:  under the line while its full height fits there; otherwise
           on the side with more room, cut to that room, its rows
           scrolling inside it — Android's own drop-down list does the
           same
covers:    only the note's own text. It is clipped to the visible note
           area — the `Scaffold` body, between the app bar and the
           bottom strip, which stands on the keyboard — and a line
           scrolled past an edge takes the picker with it, cut there
follows:   the line in the same frame. The side and the height are
           chosen again on every keystroke, caret move, edit that
           redraws the screen, and scroll that moves the field
```

```text
OD  who holds what

NoteEditorScreen ── _bodyAnchor ──────────┐
   │                                      │ CaretAnchor: a LayerLink and
   │  RowField ── anchor (one per row) ───┤ the key of the field's
   │                                      │ CaretAnchorTarget
SizedBox.expand > Stack                   │
   ├─ the note's scroll view ── field ────┘ (the target, inside it)
   └─ Positioned.fill > AtTheCaret: ClipRect > follower of that link
                                             > InlineLabelPicker
```

`widgets/caret_anchor.dart` holds the anchor and `widgets/at_the_caret.dart`
the placement. The screen picks the anchor by `_underCaret`'s row id:
the body's when it is null, else the row's own, which lives and dies
with its `RowField`.

The picker is not a child of the note's `Column`: on a short note it
would stand past the column's end, where no tap reaches it. It is not
an `OverlayPortal` either, which draws over the app bar and the strip.
Over the scroll view in the `Stack`, a tap on it reaches neither the
text beneath nor `RaiseKeyboardOnTap`.

### The picker reads the field in its own layout

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/widgets/at_the_caret.dart
    - mobile/lib/notes/editor/widgets/caret_anchor.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
```

Where the picker goes depends on where the field has just laid out
its lines, so it is decided in the follower's own layout, not in
`build` and not after the frame. Read in `build`, the field still has
the lines of the frame before; read after the frame, the picker stands
one frame at the line a wrapping word has just left. Three things make
the layout read correct:

- **The field is laid out first.** A field whose text changed marks
  the `Stack` for layout: nothing between them is a relayout boundary,
  since the scroll view gets loose constraints. The `Stack` is
  shallower than the follower and lays the scroll view out before its
  positioned child.
- **The follower is laid out every time the screen draws.** The
  token's text changing relays it out by itself; a line moved by
  another device's edit above it does not, so `update` marks it.
- **Every scroll that moves the field lays the follower out again.**
  A scroll only repaints, and the link alone would carry the picker
  with the line while keeping the side and height chosen for where the
  line was. That goes wrong when a `#` is typed on a line scrolled out
  of view: the field scrolls the line back after the frame, and a
  picker sized for the old place is cut by the app bar. The follower
  listens to each scroll position above the field (`CaretAnchor.scrolls`).
- **The field's size is read inside `invokeLayoutCallback`.**
  `RenderEditable.getLocalRectForCaret` reads the field's own size,
  and a plain layout of another render object asserts on that.

The `Stack` does not clip a positioned child that fills it — it clips
only what overflows it — so the `ClipRect` is what keeps the picker off
the app bar and the strip. And the `Stack` fills the body through
`SizedBox.expand`: sized by the scroll view, it would end under a short
note and cut the picker there.

### The focus moving between two rows is said by the editor, not by a `Focus`

```yaml
trap:
  binds:
    - mobile/lib/notes/editor/note_editor_screen.dart
    - mobile/lib/notes/editor/open_note_editor.dart
```

Flutter notifies only the focus nodes whose focus changed: those on
one side of the move and not the other. The `Focus` the screen keeps
around the rows (`_rowsFocus`) is an ancestor of both rows, so it hears
nothing when the focus goes from one row to the next. The screen learns
of it because the editor notifies its listeners whenever a row gains
or loses the focus (`_rowFocused`). Leaning on the `CaretMoved` that
the move sends is not enough: its answer notifies, but a second move
with nothing typed between sends no `CaretMoved`, and a core that does
not answer notifies nothing. Without the notification the picker keeps
offering the token of a row the person has left.

## Where the rules are not

```yaml
not in Dart:   what a list marker is, when one continues, how numbered
               lines renumber, how typing groups into undo steps, what a
               checklist is, which section a row is in, what order the
               rows read in, what a tick carries with it, where a dropped
               row lands and at what level, which notes a view holds,
               which labels a typed token finds, which marks are on at
               the caret or over a selection, how long a title may be,
               which characters a title folds into a space
not sorted:    nothing under lib/notes/editor/ sorts, ranks or compares
               rows; the core answers the order and the shell draws it
not compared:  no two label names are compared for sameness; the `#`
               picker offers Create for any token, and a name in use
               comes back as the id of the label holding it
not batched:   no operation is coalesced or debounced before it is sent.
               The typing undo step ends 1000 ms after its first edit or
               at any non-character operation, and that is the core's
               rule — a shell-side batch re-decides it
```
