# The note editor screen

> **The operations here have a successor.** ADR-0039 moves every edit
> into the Rust core, and
> [`core/doc/architecture/document.md`](../../../core/doc/architecture/document.md)
> is to be their specification: a note's body is one text with
> attributes per line there, a marker stays text on the line and showing
> checkboxes is a register on the note. The layout, the controls and the
> traps below still describe the app that runs.

The layout, the controls and the one gesture that attaches a label. The state
behind all of it is [`editor.md`](editor.md).

## The note is one scrolling column, header to footer

`AppFlowyEditor` takes a `header` and a `footer`, and `PageBlockComponent`
renders them as the first and last items of the same scroll container that
holds the document's nodes. The editor screen uses both: the attention strip
and the title ride in the header, the note's labels in the footer. Nothing
of the note is outside the editor any more except the app bar and the
bottom strip.

**That is one decision, not two.** The labels belong under the body — that
is where Keep puts them and where the task that built this asked for them —
and once they are inside the editor's scroll container, a title pinned above
a body scrolling under it would leave the note in two independently moving
pieces. Keep scrolls the title away with the note too.

The consequence worth knowing: the header holds a `TextField`, inside a
scroll container AppFlowy owns. It works because `PageBlockComponent` wraps
both header and footer in `IgnoreEditorSelectionGesture`, so tapping the
title is not read as a gesture on the document.

### The title wraps, and its key moves on to the body

A long title wraps over as many lines as it needs. There is no cap and there
should not be one: the title rides in the same scroll container as the body,
so a title of ten rows pushes the body down and scrolls away with it rather
than competing for a box of fixed height. A one-line field would not wrap but
*scroll*, leaving the beginning of a long title off the left edge with no way
to see the whole of it.

**Wrapping and the key the keyboard offers are one decision, not two**, which
is why the field states all four properties instead of taking the defaults.
`TextField` derives the keyboard type from `maxLines`, and `EditableText`
derives the action from the keyboard type — so `maxLines: null` on its own
would swap the checkmark that ends the edit for an Enter key that breaks the
line, which is the other half of what a title should not offer.
`TextInputType.text` is the pairing that keeps Android's multi-line input flag
off the field, on which its IME draws its own return key whatever action was
requested ([below](#letting-a-textfield-wrap-changes-the-key-on-the-keyboard));
Flutter's
assertion only forbids the reverse, a `newline` action on a `text` keyboard.

So the key is `next` on every platform, and Enter on a hardware keyboard does
what the key does. **A line break can therefore arrive in the title but never
be typed into it**: one pasted, imported, or carried in by sync renders as a
break and is never rewritten or stripped.

**The action hands the caret to the end of the body**, not to its start —
otherwise the next thing typed would land in front of the text already there.
On an empty body the two are the same position. `onEditingComplete` is what
carries this, and supplying it replaces Flutter's whole default for the
action, `clearComposing` included; the field is given one even on a note that
refuses edits, because the default it would otherwise run is `nextFocus()`, a
walk of the focus tree, and a read-only field still holds an input connection
on web and on macOS.

**Then the note scrolls to the bottom of its column.** Placing a caret is not
showing it — nothing here reveals a selection it did not place from a gesture
— so on a long note the caret would land below the fold with the keyboard over
it. The scroll goes to the maximum extent rather than to the caret, which
needs no arithmetic and no test of what was already visible: a note too short
to scroll has a maximum extent of zero and does not move. AppFlowy's own two
levers are both wrong for it, and differently wrong per platform:
`jumpToBottom()` is an empty method on mobile, and `jumpTo(index)` is guarded
by the visible range on desktop and unguarded on mobile, so it would drag a
short note's title off the top of one platform and not the other.
`editorState.scrollableState` is the scroll view itself and is neither.

**The space around the title is stated, and the field's own floor is
dropped to state it.** Keep leaves about 45dp between the app bar and the
title and about 24 between the title and the body's first line box; this app
had 8 and 8, and neither was chosen — both are `InputDecoration`'s default
content padding. Worse, an ordinary decoration floors its container at
`kMinInteractiveDimension`, so a one-line title stood exactly 48dp tall
whatever its text measured ([below](#an-inputdecoration-floors-its-container-at-48dp-unless-it-is-collapsed)).
`InputDecoration.collapsed` zeroes the padding, drops the floor and keeps the
hint, which leaves `_Title` stating all three figures itself. The padding
sits on the title rather than on the header's `Column`, so a note carrying an
attention or a copy strip keeps that strip's own rhythm instead of gaining
45dp above it.

#### An `InputDecoration` floors its container at 48dp unless it is collapsed

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

`_RenderDecoration` sizes the container to
`max(contentHeight, kMinInteractiveDimension)` unless the decoration is
dense, collapsed or expanding (`input_decorator.dart:1120`, Flutter 3.41) —
so a field whose text is 30dp tall reports 48, and the 18dp of difference is
distributed around the text where it reads as spacing somebody chose. It is
the right default for a form and the wrong one for a note's title, which is
a line of the note and not a control. `isDense: true` drops the floor but
keeps a padding of its own; `InputDecoration.collapsed` drops both and is
the only one of the three that leaves nothing implied — it keeps `hintText`,
so the empty title still reads `Title`.

**`NoteLabelChips` offers one gesture and no field.** Tapping any chip opens
the label-selection screen through `openLabelSelection` — the same function
the more menu calls, which is what makes "the same route" a fact rather than
a coincidence. There is no add-label box, because the editor already offers
two ways in (that screen, and the `#` picker below), and the chips carry no
delete handle, because removing one lives on the screen a tap opens and two
gestures on one small target is how a label gets removed by someone who
meant to look at it. An unlabelled note renders no strip at all; an empty
one inside the scroll container would be a permanent gap under every note.

#### Letting a `TextField` wrap changes the key on the keyboard

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

The two look like separate settings and are one chain: `TextField` derives
the keyboard type from `maxLines` (`maxLines == 1 ? text : multiline`) and
`EditableText` derives the action from the keyboard type (`multiline` →
`newline`, anything else → `done`). So `maxLines: null` alone turns a
field's checkmark into an Enter key. Wherever both matter, state all four —
`maxLines`, `keyboardType`, `textInputAction`, and a callback — and read
Flutter's assertion the right way round: it forbids only a `newline` action
on a `text` keyboard, so `next` is available with either type. The editor's
title is the case (`B017`).

#### A programmatically placed caret is not scrolled into view

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

Not by AppFlowy, and not by anything under it. The editor scrolls for a drag
and for its own arrow-key commands and for nothing else, so a selection this
app places — the title's handoff to the body — can land below the fold with
the keyboard over it. Neither of the two levers on `AppFlowyScrollService` is
the answer, and they fail differently per platform: `jumpToBottom()` is an
*empty method* on mobile, and `jumpTo(index)` is guarded by the visible range
on desktop and unguarded on mobile. `editorState.scrollableState` is the
`ScrollableState` of the one list the whole note is rendered in — the same
handle AppFlowy's own mobile scroll service reads its extents from — and it
behaves the same everywhere.

### The title carries the controls that act on it

Two controls stand over the title: the menu that manages the checkbox mode,
at its top-right corner, and a button that empties the field, at the end of
its last line. Both are drawn *over* the field and neither is laid out beside
it — in Keep the title's text runs under them rather than reflowing around
them — so the field keeps no permanent right inset. One always-lost column on
every line of every title costs more than the occasional overlap on a last
line that runs to the edge.

**Each is anchored to an edge the field reports, never to its height.** The
title wraps to any number of lines and has no cap, so nothing here can be
told where a line box is; but a `Stack` whose only unpositioned child is the
field takes the field's own size, and that turns "the first line box" into
`top` and "the last" into `bottom` whatever the title measured. The menu
takes the first and the clear button the last.

**The clear button sits at the field's right edge rather than at the end of
the text.** Following the text's trailing edge would mean a second, hand-kept
copy of the field's own layout — a `TextPainter` at the field's width, in the
field's style, remeasured on every keystroke — to place a control the field's
own bottom edge already locates.

**Each control is centred on its line box, and its touch target is taller
than that box, so the overhang goes inside the stack.** The line box is 30dp
and the target is the platform's own — 48dp where a finger is the pointer and
the 40dp fill itself where a mouse is (`ThemeData.materialTapTargetSize`) —
so a control overhangs its line by the same amount at each end. That overhang
is taken *out of* the space around the title rather than added to it, because
a child hanging past its `Stack` is not merely clipped
([below](#a-child-that-overhangs-its-stack-is-one-no-tap-reaches)); the field
still stands 45dp below the app bar. What the anchor gives back the other way
is the 4dp an M3 icon button leaves between its target and its fill, so that
the *fill* ends on the note's own ruler — the line the app bar's trailing
action already ends on.

**While the menu is showing, the clear button steps one control in.** The two
are fills on line boxes 30dp apart, so pinning both to the same edge stands
them on top of each other on any title of one or two lines, which is most
titles. One rule that needs no measurement can never collide; stepping in
only where the collision is real would mean laying the field out first to
learn its height, and a threshold in dp somebody has to defend. The cost is
that on a three-line checklist title the `×` is a control's width in rather
than flush. The menu's presence and the step-in are driven by the same
`ListenableBuilder` on the document root, which is what makes both happen in
the frame the boxes appear in.

**The clear button is on screen only while the title has the caret and
something in it**, read off the controller and the focus node — both already
the screen's, neither of them state this control keeps. Two objects and not
three, because the node is the whole answer to which field holds the caret:
the screen keeps it honest in both directions
([below](#formatting-belongs-to-the-body-and-the-bar-says-so)). A note being
read carries no controls over its text. **Clearing is not undoable, and that
is not a gap**: the title is one plain string on the record and not part of
the editor's document, so the strip's undo never saw it, and Keep offers no
undo on it either.

**The two wear different chrome, because they have different problems.** The
menu is a bare `more_vert` with no fill at all (`AppTheme.bareGlyphs`): it
sits in a corner with nothing under it, and a glyph at the strength of the
note's own text is what makes it read as part of the note rather than as
chrome parked on it. The clear button wears the rounded pill every other
action wears, note-coloured with the rest, because it is drawn over live text
and an opaque fill is the only thing that keeps its glyph and the letters
under it from colliding. A last line running to the right edge loses its tail
behind the pill, and that is what the fill is for.

Both refuse a note this device may not write, and both answer a tap through
`SayWhyDisabled` the way the app bar's controls do. A note in the trash can
still take the caret in its title, so the clear button is drawn there and has
to refuse rather than be absent; whether such a note should take a caret at
all is `B030`'s question and not this one's.

#### AppFlowy hands focus to itself for one class of caret move only

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

The keyboard service requests focus for its own node from
`_onSelectionChanged`, but only inside the branch that tests
`editorState.selectionUpdateReason == SelectionUpdateReason.uiEvent`
(`keyboard_service_widget.dart`). A selection that arrives any other way —
`editorState.selection = ...`, or a transaction with no reason on it — places
the caret and moves no focus at all. So a caret the app places itself lands
in the body while Flutter's focus stays wherever it was, which on this screen
is the title, painting a second cursor beside the real one.

That is why the screen closes the loop itself
([below](#formatting-belongs-to-the-body-and-the-bar-says-so)) rather than
trusting the package to: `_addAChecklistLine` restores its caret with the
plain setter, and its restore is the screen's own route into the body.

No widget test that *taps* the body would have said so — in a widget test the
tap moves focus and on a device it does not, which is why the tests here
place the caret on the editor's state instead.

#### Unfocusing the title closes the editor's keyboard

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

`_titleFocus.unfocus()` is the obvious way to take the caret out of the
title, and it drops the keyboard under the user. `UnfocusDisposition.scope`
— the default — hands focus to the enclosing `FocusScope`, which is an
*ancestor* of the editor's own node rather than a descendant of it. So
`KeyboardServiceWidgetState._onFocusChanged` finds its node unfocused, finds
the new primary focus is not one of its children, and calls
`textInputService.close()` (`keyboard_service_widget.dart`).

Focus is handed **to** the editor instead, through the published
`keyboardService.enable()`. It lands on the same node the package's own
`uiEvent` path lands it on, so nothing downstream sees a state the package
does not already produce, and the title's field gives its focus up as a
consequence rather than being told to.

#### `selectionExtraInfo` outlives the caret move that set it

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

Nothing clears it on the way past. `EditorState.selection = ...` does not
touch it, and `EditorState.apply` only overwrites it when the transaction
carries one of its own (`editor_state.dart`) — only
`updateSelectionWithReason` assigns it unconditionally, from its own
`extraInfo` argument. So the `selectionExtraInfoDoNotAttachTextService` the
title sets when it takes the caret is still standing at the *next* caret
move, and the keyboard service returns at the first line of
`_onSelectionChanged` without attaching the IME for a caret that is now real.

That is why handing the caret back to the body hands the IME over with it
(`keyboardService.enableKeyBoard`) rather than leaving the attach to the
service: the title's field closes its own connection the moment it loses
focus, and a service that returned early has not opened one to replace it.
Re-attaching a connection the service did attach is inert — `attach` reuses
a live connection and re-sends the same editing value.

The path this is reachable on is the app's own: the title takes the caret
from the body, and the caret goes back with the plain setter. A tap in the
body goes through `updateSelectionWithReason` and clears the flag on the way,
which is also why a widget test on this host cannot reproduce it — the test
host builds the desktop selection service, whose tap handling clears the flag
before the caret comes back.

#### A programmatic controller write never calls `onChanged`

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

`EditableText` fires `onChanged` from `_formatAndSetValue`
(`editable_text.dart:4579`, Flutter 3.41), which the IME and the field's own
actions reach and a write through the `TextEditingController` does not — the
class documents the same about `inputFormatters`. So `controller.clear()`
empties what is on screen and tells nobody: a button that only wrote the
field would leave the old title on the record, and the note would show an
empty title while still carrying its old one. Whoever writes the controller
reports the edit itself.

#### A child that overhangs its `Stack` is one no tap reaches

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

`clipBehavior: Clip.none` buys back the *painting* of a child positioned past
its stack's bounds and nothing else. Hit testing is not clipping:
`RenderBox.hitTest` refuses any position outside its own size before it ever
asks its children, so a control hanging over the edge is drawn, looks
pressable, and silently answers nothing. The fix is not a clip setting but a
bigger box — here the field carries the overhang as padding inside the stack,
and the space around the title pays for it, so every control's target lands
inside the box that hit-tests it.

### Every line sits at one pitch, and an empty body says `Note`

`note_editor_style.dart` holds both halves of that, because both are
AppFlowy defaults that are wrong for a note rather than for a document.
`noteEditorStyle` supplies the `EditorStyle`; `noteBlockComponentBuilders`
supplies the four builders a note has at all — a page, a paragraph, a
heading and the net under anything else (["What a note may
carry"](editor.md#what-a-note-may-carry-and-why-it-is-narrower-than-appflowys-default)).
Neither takes a `BuildContext` — a `ThemeData` is enough, which is what lets
both be asserted on without pumping a tree.

**One pitch takes three settings, and none of them alone is enough.** A
newline starts a new paragraph node, so what separates two typed lines is
block spacing while what separates two wrapped lines is the text's own line
height. Three defaults contributed to the difference:
`BlockComponentConfiguration.padding` (`vertical: 4`, so 8px between two
paragraphs), `EditorStyle.padding` (`vertical: 8`, and applied around
*every* block rather than once around the document — see
[below](#editorstylepadding-is-per-block-not-around-the-document), 16px
more), and
`applyHeightToFirstAscent` / `applyHeightToLastDescent`, both false, which
lay a single line out at the font's own ascent and descent instead of at
`fontSize × lineHeight`. Zeroing the two paddings without the height
behaviour would overshoot and make a newline *tighter* than a wrap; setting
the height behaviour makes every line box exactly one line tall whatever
the font measures, so the two pitches are equal by construction rather than
by a coincidence one font change undoes. Only the paragraph loses its block
padding — a heading keeps the spacing its block type needs.
`applyHeightTo*` has no per-block override in this version, so a heading
does get its full line box; that is accepted, and if it ever needs its own
figure the answer is a `textStyleBuilder` with an explicit `height`, not a
retreat from this.

**Which pitch that one pitch is, is Keep's and is stated.**
`noteBodyLineHeightRatio` is 1.25 — 16sp body text in a 20dp line box,
measured off a Galaxy S23 frame where 3px is exactly 1dp — against
Material's `bodyLarge`, which carries 1.50 because that is a document's
figure. It lives in `note_editor_style.dart` and is read twice: by
`noteEditorStyle`, which is what lays a line out, and by
`noteBodyLineHeight`, which is what everything else measures a line
against. It is set as `TextStyleConfiguration.lineHeight` and never as a
`height` on the text style, for the reason [below](#a-height-on-the-notes-text-style-is-overwritten-by-textstyleconfigurationlineheight);
the title states the same ratio for itself, since a title that wraps
belongs to the note rather than to a document.

**The caret is neutral and 1dp wide, in both text stacks.**
`AppTheme.noteCaret` is `onSurface` — the note's own text colour, which is
how Keep draws it (`#686868` against black text in light, `#E9EAEE` against
`#FCFCFE` in dark) and what keeps it legible on a coloured note for the same
reason the words on it are. The accent it replaces put an amber stroke in a
note of black text, and the title took it from the theme while the body took
it from `EditorStyle`, so the two were free to disagree. `noteCaretWidth`
states the width the same way, over AppFlowy's packaged 2.0 and Flutter's
identical `TextField` default. The *selection* keeps the accent: it is not a
caret, and nothing was measured about it.

#### A `height` on the note's text style is overwritten by `TextStyleConfiguration.lineHeight`

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

`AppFlowyRichText` builds every run as
`textStyleConfiguration.text.copyWith(height: textStyleConfiguration.lineHeight)`
— in `getTextSpan`, in `getPlaceholderTextSpan`, and again in
`adjustTextSpan` — so the `height` on the style handed to
`TextStyleConfiguration.text` never reaches the screen, and the packaged
`lineHeight` of 1.5 is what the note is laid out at. Nothing warns: the
style is accepted, the field is read back exactly as it was set, and the
note simply renders at a pitch nobody chose. The pitch is a `lineHeight:`
on the configuration, and a test that asserts it has to assert it there.

**The placeholder belongs to the body, not to a line.** Keep's body is one
field and `Note` is its hint: on screen whenever the body is empty, focused
or not, and never on a blank line inside a note that has text. AppFlowy's
rule is the other one — a hint on whichever empty paragraph holds the caret
— so `showPlaceholder` is supplied and answers only for the single empty
paragraph a wholly empty document consists of. It is presentation and
nothing else: the placeholder is a sibling `RichText` drawn behind the
document, never written into a `Node`, so it cannot reach `content_json`, a
snapshot, or the preview on a card. Replacing the packaged hint also
removes `Type '/' for commands` from desktop and web, which is now the only
honest thing it could say: there is no slash menu in a note any more
([`editor.md`](editor.md)).

#### `EditorStyle.padding` is per block, not around the document

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

`PageBlockComponent` wraps *each top-level node* in a
`Container(padding: editorState.editorStyle.padding)` — both in the
shrink-wrapped `Column` and in the `ScrollablePositionedList` branch — so a
vertical figure there is not an inset at all: it is paid above the first
line, below the last, and twice over between every pair of lines a return
separated. The note editor carried `vertical: 8` believing it was the
document's inset, and it was 16 of the 24px that stood between two typed
lines while two wrapped ones sat at the text's own pitch — two thirds of a
gap that the block padding alone could not account for. The name says
document; the code says line spacing. A note's inset is the header's and the
footer's own padding (`B015`).

## A new note opens focused; an existing one opens to be read

`NoteEditorScreen` passes `autoFocus: widget.justCreated && !readOnly` to the
`AppFlowyEditor`. A note created *for* this screen opens with the caret at
the start of its body and the keyboard up — the user asked to write
something, and Keep behaves the same way — while an existing note opens with
nothing focused and no keyboard, because it is something to read until it is
tapped.

**`justCreated` carries both halves of that distinction and the discard.**
Only the caller that created the note knows which case this is (the note
itself cannot say), and it is the same fact that decides whether backing out
of an empty note discards it. So the flag stays one flag.

**Nothing here requests focus by hand**, and that is deliberate.
`AppFlowyEditor` places the selection in a post-frame callback from its own
`initState`, guarded by `editable`, and the soft keyboard follows from the
`uiEvent` reason it uses rather than being asked for separately. Three
properties come free with that and would have to be rebuilt by any
`FocusNode` of ours: a screen popped before its session arrives never builds
an editor and so never asks for anything; a version arriving from the
account swaps the `EditorState` through `didUpdateWidget` and cannot steal
the caret; and placing a selection applies no transaction, so an untouched
new note is still empty and still discarded.

**The title's handoff is the one exception, and it costs none of those**,
because it is the same call rather than a `FocusNode` of ours:
`updateSelectionWithReason(..., SelectionUpdateReason.uiEvent)`, which is
exactly what `autoFocus` performs. The `uiEvent` reason is the branch the
keyboard service reads to take focus and attach the IME, so the keyboard
follows the caret without being asked for; it is not a transaction, so `F006`
stands — a new note handed off to and then backed out of is still empty and
is still discarded. Nothing else on this screen may reach for focus without
meeting the same bar.

**The title is never the autofocus target.** Focusing it would raise the
keyboard too and look right in a screenshot, while putting the first thing
typed in the wrong field. In Keep the title is reached by tapping it.

**The title does have a `FocusNode` of the screen's own, and it clears none
of the above**, because nothing drives it. It exists so the screen can *read*
which of its two fields the caret is in, which is what decides whether
formatting is offered; the bar above is about requesting focus, and this asks
for none.

## A tap always brings the keyboard back

`RaiseKeyboardOnTap` wraps the editor and, while the keyboard is down, closes
the IME connection on pointer-down. It does not raise anything itself: the
editor's own tap handling re-attaches a moment later, and it is that attach
which shows the keyboard — but only if it is allowed to run at all. Left
alone, AppFlowy's text input service returns early for a value it already
holds, so on Android a tap landing where the caret already is raises nothing
([below](#appflowy-does-not-re-show-the-keyboard-for-an-unchanged-texteditingvalue)).
That is not a corner case:
every tap in the white space of a short note resolves to the end of the
document, and an empty note has nothing else to tap.

**"While the keyboard is down" is the view's answer, not a `MediaQuery`'s.**
The `Scaffold` this sits in removes the bottom view inset from the
`MediaQuery` it gives its body, so a widget in there is told the keyboard is
down while it is up — and every tap mid-typing closed and re-opened it
([below](#a-scaffold-hides-the-keyboard-from-its-own-body)).

**The screen now carries two `Listener`s for two different reasons, and they
are deliberately not one widget.** The trash notice speaks *after* the fact,
so it fires on the way up and compares the position against the way down —
otherwise a scroll would announce itself. This one has to run *before* the
editor's own tap handling, so it fires on the way down and makes no slop test
at all. One abstraction over two different events would fit neither.

Both are `Listener`s rather than `GestureDetector`s for the same reason: a
recogniser here would enter the arena and take caret placement, selection and
scrolling with it.

One consequence, accepted: **a drag that the document is too short to scroll
now raises the keyboard.** The gesture ends where the caret already is, the
editor emits the selection anyway, and the connection this closed lets the
attach through. On a note long enough to scroll the scroll wins and nothing
is raised — verified on a device both ways.

### AppFlowy does not re-show the keyboard for an unchanged `TextEditingValue`

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

`NonDeltaTextInputService.attach` returns at its first line when the value it
is handed equals the one it holds, and `TextInputConnection.show()` is below
that return — so on Android a tap that resolves to the position the caret
already has updates the selection and raises nothing. Every tap in the white
space of a short note resolves to the end of the document, so the *second*
one is swallowed; an empty note cannot get its keyboard back at all. The
desktop path hides this: its selection service consults the registered
gesture interceptors, and the keyboard service's own `canTap` closes the
connection first, which is what makes the following attach pass the guard.
The mobile selection service keeps that interceptor list and never asks it.
`RaiseKeyboardOnTap` does from this side what the desktop interceptor does
(`B013`).

### A `Scaffold` hides the keyboard from its own body

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

`resizeToAvoidBottomInset` is what shrinks the body around the keyboard, and
the way it does that is `MediaQuery.removeViewInsets(removeBottom: true)`
around the body slot (`scaffold.dart:2760`) — the body has been resized
already, so the inset would be counted twice. A widget inside there asking
`MediaQuery.viewInsetsOf(context).bottom` is therefore told zero while the
keyboard is up. `RaiseKeyboardOnTap` shipped that way for an afternoon and
closed and re-opened the keyboard under every tap mid-typing; the question
goes to `View.of(context).viewInsets` instead, which is the window's own and
nobody's to remove. The trap is worse than a wrong answer: its unit test
passed, because a widget pumped on its own gets a `MediaQuery` derived
straight from the view. What caught it is mounting the widget in a `Scaffold`
the way the screen does.

## A note that refuses edits keeps the keyboard down

Disabling the hook is not enough, and `editable: false` is not either.
`AppFlowyEditor`'s keyboard service attaches the IME on *any* non-null
selection without asking whether the editor is editable, and a read-only note
is still selectable — that is what keeps it copyable. So a tap in a trashed
note used to raise an inert keyboard over half the note
([below](#editable-false-does-not-keep-the-ime-shut)). `B030` has since taken
the tap out of it, and left the long press: a range is a non-null selection
too, so the lever below is still the one that keeps the keyboard down.

The only lever is `disableKeyboardService`, and it is spent per platform,
because the service is also what carries the `commandShortcutEvents` — copy
and select-all from a hardware keyboard:

- **Android and iOS drop it** (`readOnly && _hasASoftKeyboard`). There is no
  hardware keyboard to carry the shortcuts for, so the service carries
  nothing this app uses there.
- **Desktop and web keep it.** Ctrl/Cmd+C is the copy path there, and there
  is no soft keyboard to raise, so it costs nothing.

**Which is why the selection popup below survived `B030`.** When this was
written the argument was that the service costs nothing on a touch platform
*because there was no copy affordance there at all* — and there is one now.
On Android the popup is the only way a trashed note's text gets out, since
the shortcuts went with the service. So `B030` took the caret from a note
that refuses edits and left the range standing
([below](#a-note-that-refuses-edits-refuses-the-caret-and-holds-one-selection)).

Selection and scrolling are untouched: those are separate services, and only
the keyboard one is dropped. The platform question goes to
`defaultTargetPlatform` rather than to AppFlowy's `PlatformExtension`, which
resolves through `dart:io` and could not be overridden in a test. Mobile web
loses Ctrl+C on a read-only note, accepted: a browser on a phone is a
soft-keyboard platform first.

### `editable: false` does not keep the IME shut

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

And there is exactly one lever that does.
`KeyboardServiceWidgetState._onSelectionChanged` attaches the text input
service on *any* non-null selection and never asks `editorState.editable`;
the attach ends in `TextInputConnection.show()`. A read-only note still
resolves a long press into a range — that is what keeps it copyable, and
`B030` left it standing while taking the caret — so it raised a keyboard
nothing could be typed into. Nothing intercepts that:
`AppFlowyKeyboardServiceInterceptor` sees IME *deltas*, not the attach;
`closeKeyboard()` is `TextInput.clearClient` and not `TextInput.hide`, so it
races the attach rather than undoing it. Only `disableKeyboardService: true`
stops it, and it takes the `commandShortcutEvents` — copy and select-all —
with it, which is why the note editor spends it per platform (`B016`).

## A note that refuses edits refuses the caret, and holds one selection

Two rules, and they are one property of one note: **while a note refuses
edits its body holds no caret, and the note holds one selection rather than
one per field.** `widgets/read_only_selection.dart` owns both, wrapped
outside `SelectionActions` so its listener is registered first and the caret
is gone before the popup host is asked what to show.

```yaml
a collapsed selection in the body:  cleared as it arrives
a range in the body:                kept, and it takes the title's
                                    selection and its focus
a range in the title:               kept, and it clears the body's
a note frozen under a caret:        loses it; a standing range survives
a note the device may write:        untouched, and holds no listener at all
```

**The caret goes because a caret means "type here."** Every other control on
the screen says a trashed or frozen note cannot be written, and the title
already refuses one for free — `TextField(readOnly: true)` resolves
`showCursor` to `!readOnly` (`editable_text.dart`). Only the body disagreed,
and it is the body that was brought to the title's behaviour rather than the
other way round. This reverses the half of `B016` that kept the caret on
purpose.

**The range stays, and this app differs from Google Keep there deliberately.**
Keep will not let you select the text of a trashed note at all; Keep also has
no conflict copy whose text is worth rescuing, and this app does until
conflict resolution stops needing one (`conflict-review.md`). On Android the
popup over a range is the only route off the device, because
`B016` dropped the keyboard service there and Ctrl+C with it
([above](#a-note-that-refuses-edits-keeps-the-keyboard-down)). No ADR: this
is one screen's behaviour, and `ADR-0024` says a frozen record is shown
read-only without reaching its selection.

**The value is refused, never the gesture.** What separates a caret from a
range is which gesture made it, and the package's `registerGestureInterceptor`
cannot be used to tell them apart: the mobile selection service keeps the
interceptor list and never asks it. A rule built on it would pass a widget
test — which always builds the desktop service (`testing.md`) — and change
nothing on the phone it was written for. So the collapsed selection is
cleared as it arrives instead. Both services listen to `selectionNotifier`
themselves and drop their painted cursor when it goes null, so nothing else
has to be told.

Three shapes rejected on the way, each for a reason that still holds:

```yaml
disableSelectionService: true:
  takes the range, the drag handles and the magnifier with the caret, so
  copy, select all and share go too

a transparent cursor colour:
  the state still holds a caret, so the popup and every rule reading
  `selection.isCollapsed` go on believing there is one. A painted lie

a platform branch:
  a caret means "type here" to a mouse as much as to a finger, and the title
  refuses one on every platform already
```

**Neither direction of the one-selection rule could be built on focus**, which
is what the screen's own pair for a live note is built on:
`_onTitleFocusChanged` takes the body's caret when the title gains focus, and
`_onBodyCaretChanged` gives the title's focus up when the body takes the
caret. Both are inert on a note that refuses edits
([below](#disablekeyboardservice-leaves-the-body-with-no-focus-node)), so both
directions here are *watched* on the two selections themselves. What a range
in the body then takes from the title is both its selection and its focus,
and the focus is not optional
([below](#a-read-only-field-still-draws-a-handle-over-a-collapsed-selection)).

**The clear is plain, and that is deliberate.** `_onTitleFocusChanged`
routes its own clear through `selectionExtraInfo`, so the keyboard service
does not close an IME the title is at that moment attaching. There is
nothing to protect here — a read-only note on a phone has no keyboard
service at all — and that key outlives the caret move that sets it
([above](#selectionextrainfo-outlives-the-caret-move-that-set-it)): a flag
set here would still be standing for the next caret the screen places with
the plain setter, on a note restored underneath it.

**What desktop and web lose is click-then-Ctrl+A.** A click in the body no
longer leaves a selection, so the hardware shortcuts have nothing to act on
until a drag-select or a right-click. Accepted: a drag-selected run still
copies, which is the case that matters.

**On desktop a press over the title already clears the body's selection, for
a reason of the package's own.** AppFlowy wraps its `header` in
`IgnoreEditorSelectionGesture`, whose `canTap` interceptor refuses a press
inside it, and the desktop selection service answers a refused press with
`updateSelection(null)` (`desktop_selection_service.dart`) — while the mobile
service keeps the interceptor list and never asks it, so nothing of the kind
happens on a phone. A widget test always builds the desktop service
(`testing.md`), so a test that long-pressed the title would pass without this
rule and prove nothing about the device it was written for. The routes that
put no pointer over the editor are what the rule is really for and what its
test drives: `Select all` in the title's own popup, and Ctrl+A beside it.

### `disableKeyboardService` leaves the body with no focus node

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

`AppFlowyEditor.focusNode` is passed to `KeyboardServiceWidget` and to
nothing else (`editor.dart`), and `disableKeyboardService: true` builds no
`KeyboardServiceWidget` at all — so `editorState.service.keyboardService` is
null and the body of a read-only note on a phone has no focus to take.
Anything built on focus there is silently inert: `_onBodyCaretChanged` asks
the keyboard service for focus and finds none, so the title is never asked
to give its own up, and `_onTitleFocusChanged` fires once and never again,
because a focus listener fires on *change* and the title's focus has stopped
changing. What the read-only rules on this screen *watch* is therefore the
selections themselves, not focus — though the title's focus is still what
they take, for a reason of the framework's rather than the package's.

### A read-only field still draws a handle over a collapsed selection

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

`TextField(readOnly: true)` paints no cursor — `showCursor` resolves to
`!readOnly` — so collapsing its selection looks like the whole of taking a
selection away. On a touch platform it is not: `SelectionOverlay` builds a
*start* handle for a collapsed selection and hides only the end one
(`text_selection.dart`, `_buildStartHandle`/`_buildEndHandle`), so the
collapsed drag handle goes on sitting over the field.

**Clearing to `TextSelection.invalid` does not do it either**, which is the
half that costs an afternoon. `RenderEditable.paint` pushes no handle leader
layer for an invalid selection, so it looks like the answer — but
`EditableTextState._didChangeTextEditingValue` puts the cursor back at the
end of the text the moment a *focused* field is left holding one, and the
framework's own comment there says it is done at that point rather than on
focus precisely because doing it on focus "makes selection handles visible on
Android". A focused field always holds a valid selection.

So the handle goes when the overlay does, and the overlay is disposed by
losing focus (`EditableTextState._handleFocusChanged` →
`_updateOrDisposeSelectionOverlayIfNeeded`). That is the mechanism two
ordinary fields already use on each other, and the reason the note's
one-selection rule takes the title's focus and not only its selection.

**Taking it needs no platform test**, which is the part that looks wrong
until it is checked. `unfocus()` hands focus to the enclosing `FocusScope`,
an ancestor of the editor's own node, so it should take the hardware Ctrl+C
down with it — except that wherever the editor still has a keyboard service,
that service calls `focusNode.requestFocus()` for every selection arriving as
a `SelectionUpdateReason.uiEvent` (`keyboard_service_widget.dart`), which is
what a gesture-made range is. `ReadOnlySelection` is registered first, so its
unfocus is transient exactly where it would have cost something and
load-bearing exactly where the service was dropped and nothing is left below
the title to feed.

## What a selection in the note offers

The popup a selection raises is the platform's own, entry for entry.
`AdaptiveTextSelectionToolbar.editable` builds its list through
`EditableText.getEditableButtonItems` — the call a `TextField` makes — so
the two fields of one note offer the same things in the same order under the
same words *by construction*, and not by being kept in step. Which buttons
those are is therefore not written down here, and adding one, reordering one
or renaming one in this app's words is the thing to not do.

What this app decides is which callback is non-null, because that is what the
framework reads as "this entry applies". Every rule is
`EditableTextState`'s, restated against an `EditorState`
(`widgets/note_selection_toolbar.dart`):

```yaml
cut:        a range, on a note that takes edits
copy:       a range
paste:      a note that takes edits, and something on the clipboard
select_all: the note says something, and the selection is not already all
            of it — on iOS, a caret instead
share:      Android and iOS, on a range that is not all whitespace
look_up:    never. iOS-only in the framework, and iOS is `F037`
search_web: never, for the same reason
live_text:  never. It is a camera feature this app does not offer
```

A caret therefore offers paste and select all and nothing else, which is
what a field offers and the only way to paste into a note on a phone at all.
A note that refuses edits keeps copy, select all and share — the set a
`readOnly: true` field carries, and
[the only way a trashed note's text leaves an Android device](#a-note-that-refuses-edits-keeps-the-keyboard-down).
**That row is the only one a read-only note ever raises**, because its body
holds no caret to re-tap
([above](#a-note-that-refuses-edits-refuses-the-caret-and-holds-one-selection)) —
so cut, paste and the caret's own two entries are unreachable there rather
than merely refused.

**Two hosts, because AppFlowy has a hook on one platform and none on the
other.**

```yaml
touch:
  what:  widgets/selection_actions.dart, on the framework's own
         ContextMenuController — the host a TextField uses
  why:   the package's MobileSelectionServiceWidget takes no
         contextMenuBuilder at all. Its own answer, MobileFloatingToolbar,
         draws no row, hands its builder only the top of the selection, and
         wants an EditorScrollController that ADR-0030 would have it rebuild
         on every arriving version
  shows: on a range however it was made, and on a caret only when the caret
         was tapped where it already sat. Both arrive as one assignment to
         selectionNotifier; the pair that tells them apart is that the second
         tap re-assigns the *same* Selection and marks it a `uiEvent`. On a
         note that refuses edits only the first case arises: there is no
         caret to re-tap
  hides: on a scroll, on the selection collapsing, and when the note turns
         read-only under it

desktop_and_web:
  what:  AppFlowyEditor(contextMenuBuilder:), which the package inserts into
         the root overlay itself, with its own dismiss mask and keyboard
         interceptor
  why:   it exists, and it already settles the selection a right-click lands
         on before it calls the builder
```

Only one is live, because they are gated on different questions and the two
questions agree everywhere but one place: `SelectionActions` is enabled on
`_hasASoftKeyboard`, which reads `defaultTargetPlatform`, while AppFlowy
picks its selection service off `PlatformExtension`, which reads `dart:io`.
On mobile web the two disagree — `defaultTargetPlatform` says android and
`dart:io` says desktop — so a right-click there can raise the package's menu
while the touch host is also live. Accepted: `ContextMenuController` keeps
them from overlapping, and a right-click on a phone browser is not the case
this was built for. **It is also why a widget test always exercises the
desktop selection service**, whatever the target platform says.

**Paste is `pasteCommand`**, the handler Ctrl+V already runs, and
deliberately not the package's `handlePaste`: that one runs
`markdownToDocument` and makes the quotes, lists and code blocks `F062`
removed. One paste path, so `F064` has one door to fix
(`editor.md`, "AppFlowy's clipboard never hands the decoder any HTML").

**Share is the first route note text leaves this app by other than the
clipboard.** It is `SystemChannels.platform.invokeMethod('Share.invoke',
text)` — the call `EditableTextState.shareSelection` makes, so it costs no
dependency — and it is user-initiated and client-side, so `ADR-0001` and
`ADR-0011` are not in its path. It is named here because nothing in
`doc/security.md` records what may leave the device.

### The popup is held back until the clipboard has answered

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/widgets/note_selection_toolbar.dart
    - frontend/lib/notes/presentation/note_editor/widgets/selection_actions.dart
```

`Clipboard.hasStrings` is a platform round trip, so paste is the one entry
that cannot be decided in the frame the popup is raised in. Build the toolbar
directly and the row appears without Paste and grows one a beat later,
moving every button beside it out from under the finger already reaching for
one. `NoteSelectionMenu` exists for exactly this: it owns the
`ClipboardStatusNotifier`, and it renders nothing at all while the status is
`unknown`. Briefly absent beats briefly wrong.

The guard that looks like it already handles this does not.
`EditableText.getEditableButtonItems` returns an empty list "while the
clipboard status is unknown and paste is offered" — but a faithful copy of
`EditableTextState.pasteEnabled` gates paste off *because* the status is
unknown, so `onPaste` is null and the list builds anyway. The framework's
own belt-and-braces is unreachable from a correct implementation, which is
the trap: reading that branch and concluding the problem is handled leaves
the jumping row in place.

## What a selection in the note is drawn with

The two drag handles and the magnifier are AppFlowy's widgets at Material's
figures. The shape was never the problem: the package's Android handle is
already a circle with one square corner, oriented the way Material's is, and
its `MobileMagnifier` is a copy of Flutter's — the same `RawMagnifier`, the
same radius 40, the same 1.25 magnification, the same 22dp focal shift. The
numbers were, and every number is settable
(`note_editor_style.dart`):

```yaml
mobileDragHandleBallSize:          Size(11, 11)
  why: the ball is drawn at twice its width, and Material's private
       `_kHandleSize` is 22. Written as noteSelectionHandleSize / 2
dragHandleColor:                   selectionHandleColor ?? primary
  why: the exact expression Material's own `buildHandle` evaluates, so the
       body's handles and the title TextField's are one decision. The caret
       keeps B027's neutral bar: that is the mismatch a real TextField has
mobileDragHandleWidth:             0
  why: Material draws no bar up the edge of the line, only the ball
magnifierSize:                     Magnifier.kDefaultMagnifierSize
  why: 77.37 x 37.9, and public, so it is used rather than copied
enableHapticFeedbackOnAndroid:     true
  why: Android's own answer to a handle dragged over text
autoDismissCollapsedHandleDuration: noteCollapsedHandleLinger
  why: the caret's own handle is the only grip on a caret placed by touch,
       and nothing but another tap brings it back. A day is "never" said in
       the units the field takes
```

### `EditorStyle.desktop()` hardcodes every mobile field

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

`magnifierSize`, `mobileDragHandleBallSize`, `mobileDragHandleWidth`,
`dragHandleColor`, `enableHapticFeedbackOnAndroid` and
`autoDismissCollapsedHandleDuration` are not parameters of that constructor.
It sets all six in its initialiser list, to zero, zero, zero, transparent,
false and zero seconds — and `copyWith` is the only way to change any of them
afterwards.

This is not "the desktop style is a bit off on a phone". A note built with it
on Android *has* selection handles, because the touch service builds them and
deliberately extends their hit rect; they paint nothing. The caret's own
handle is torn down on the tick after it is drawn. There is no magnifier. A
user can make a selection and then never adjust it, and nothing about that
looks like a style default — which is why it went unnoticed until somebody
asked why the popup was missing.

The lever is the *constructor*, not `copyWith`: `EditorStyle.mobile()` takes
every argument `.desktop()` takes, so nothing already being passed has to
move. Its own defaults are not Material's either — an 8 ball, a 2dp bar, a
72x48 magnifier and a fixed cyan — so all six are passed explicitly, and
`note_editor_style_test.dart` asserts the numbers rather than that a mobile
style was built.

## What a link tap does, and what a read-only note is spared

The constructor also chooses the link decorator, and that is a behaviour
change rather than a styling one:

```yaml
defaultTextSpanDecoratorForAttribute:   what .desktop() hardcodes
  editable:  a 200ms timer selects the link and raises the package's
             *desktop* link menu; a double tap opens the URL
  read_only: a single tap opens the URL, and no menu is raised

mobileTextSpanDecoratorForAttribute:    what .mobile() defaults to
  tap:        opens the URL, which is what Keep does
  long_press: the package's LinkEditForm — edit and remove
```

The desktop one was live on Android and raising a desktop menu on a phone, so
taking `.mobile()` is a choice between two pieces of package UI rather than a
loss of owned UI. `F063` owns what a link tap *should* do and inherits a
better starting point than it would have had.

**A read-only note names the desktop decorator explicitly, and that is the
whole of this screen's read-only link handling.** `LinkEditForm`'s Done and
Remove both write through `EditorState.apply`, which returns early when the
editor is not editable — so on a trashed or frozen note the dialog would
open, take an edit, and drop it silently. Naming the other decorator costs one
argument and removes the dialog outright, and its own `!editable` branch does
the right thing anyway: open the link, raise nothing.

## Typing `#` attaches a label

`HashtagLabelPicker` wraps the editor and offers labels while a `#label` is
being written. **Its state is derived, not tracked**: every time
`selectionNotifier` fires, `hashtagUnderCaret` recomputes the hashtag from
the document, and that single rule covers the whole feature —

- `labelHashtagAt` requires the `#` to open a word, so `C#` and `a#b` are
  prose and a second `#` starts nothing;
- typing on narrows the list, because the query is just the text behind the
  caret;
- a space, deleting the `#`, or moving the caret away closes it, because
  each of those makes the rule return null;
- **Escape closes it for free.** AppFlowy's `exitEditingCommand` sets
  `selection = null`, and this asks the selection. There is no second
  dismissal mechanism to keep in step with the first.

`selectionNotifier` is the right signal for the reason the markup toolbar
uses it: `EditorState.apply` ends by assigning the selection, and
`PropertyValueNotifier` fires on every assignment rather than only on a
change.

**The one piece of state it does keep is the dismissal**, and it exists
because completing leaves `#Work` behind with the caret at its end — a
perfectly good hashtag the recomputation would reopen on immediately. A
dismissal names the token it was made on (path and start offset), so
deleting the `#` and typing it again asks afresh.

**The card is placed a frame late, on purpose.** `selectionRects()` reads
render objects, which during the notifier callback still describe where the
caret was *before* the keystroke; placing the card from there puts it one
character behind the text it belongs to. So the recompute runs in a
post-frame callback, coalesced to once per frame.

**What is offered is `LabelIndex`'s to decide, not the widget's.**
`matching(query)` filters through `nameContains` — the fold `compareNames`
orders by and `namesMatch` compares by, extended to containment, because a
list filtered on raw lower case while sorted on the fold hides the entry
that typing the same text again would refuse to create. `nameToCreate`
answers with the typed text whenever no *active* label answers to it, which
is why the create row can sit above matches: with "Workout" on file, `#work`
offers `Create "work"` first and `Workout` under it. A trashed label
answering to the name is still offered for creation, because nothing else
can reach it and `LabelService.idForName` restores it with the notes it
carried. The fold itself is [`labels.md`](labels.md).

**Completing is one method on `EditorSession`**, because the body saying
`#Wor` while the note carries "Work" is exactly the disagreement splitting
it across two callers would produce. It takes the hashtag *and where it
was*, rather than reading the caret, because a card outlives the frame that
opened it; if the paragraph has changed underneath, it writes nothing rather
than replacing text at offsets that now mean something else. Only the span
between the `#` and where the caret was is replaced, so completing from
inside a longer word keeps the tail.

AppFlowy's own `slashCommand` and `SelectionMenu` were not reusable: the
former returns false on mobile outright, and `SelectionMenuItem` models a
choice as a block insertion rather than as an edit plus a label.

## A list marker is text on the line

Google Keep, checked on 2026-08-21: typing `* ` at the start of a line makes
it read `• ` and it stays that glyph; `- ` and `1. ` stay exactly as they
were typed; return on any of the three writes the next marker on the next
line; and the backspace immediately after that return empties the line
without removing it. Selecting across two such lines and copying yields
plain text with the markers in it, because they *are* text.

**None of that is a block type**, and the whole of it is one idea: **an
automatic edit, atomic and undoable by the backspace that immediately
follows it.** Everything else falls out. `marker_typing.dart` holds the
three edits; `notes/domain/list_marker.dart` holds the arithmetic under them
— what a marker is, what follows one, and which run of lines a renumber
walks — with no `EditorState` beneath it, the way `ChecklistOrder` sits
under `ChecklistView`.

```
  "* " at line start, on the space
        →  "• "            the one transformation there is. "- " and
                           "1. " stay as they were typed

  return on a marked line, wherever the caret sits
        →  the tail becomes the next item, and for a numbered list
           every following consecutive numbered line is incremented

           2. two|three           2. two
           3. four        ──▶     3. three
                                  4. four

  return on a line holding only its marker
        →  the marker goes and no line is inserted: the list ends
```

**Each edit is one transaction**, so an ordinary undo takes the marker and
its renumbering back together — the rule every `ChecklistView` command
already follows.

**The pending edit lives in the editor and never in the document.** It is
armed by an automatic edit and disarmed by the next transaction that is not
that edit's own, and "not its own" is an identity check on the transaction
object off `transactionStream`. It has to be: type a character and delete it
again and the document reads the same, so a pending edit validated by
re-reading the document would re-arm itself. Once an edit is committed
nothing tracks it — delete a line out of the middle of a numbered list and
the numbers below keep their gap, which is what Keep does.

**Where the caret sits is the other half of "immediately after".** Nothing
moves it without a transaction, so a tap onto another line followed by a
backspace is ordinary deletion even though no transaction disarmed anything.

**The whole machinery is held while the note shows its checkboxes** — no
transform, no continuation, no undo — so a checklist never grows a marker.
That is `F008`'s rule, and it is one guard inside `MarkerTyping` rather than
a wrapper around the character events, because two of the three routes into
the rule are not character events at all.

**Being text is what closed the stroke.** `F008` measured and accepted a
break of roughly the marker column in the middle of a ticked bulleted line's
strike-through: `_BulletedListIcon` is a `Text` widget drawn beside the
words, so the line came out as two runs with the marker column clear between
them. Inside the delta there is one run, and nothing is painted to bridge
anything.

### A backspace arrives by three routes, and only one reads the app's list

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/marker_typing.dart
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

| Route | Where it lands |
|---|---|
| hardware key | `KeyboardServiceWidget._onKeyEvent` → the app's `commandShortcutEvents` → `backspaceCommand` |
| IME, composing or a range | `onDelete` → an inline `transaction.deleteText` |
| IME, collapsed, no composing | `onDelete` → `convertToParagraphCommand.execute` / `backspaceCommand.execute`, **the package globals, not the app's list** |

So a `CommandShortcutEvent` answers a desktop keyboard and nothing a phone
does: a soft keyboard's delete never reaches the list the app configures at
all. The seam that reaches the other two is
`AppFlowyKeyboardServiceInterceptor`, registered through
`editorState.service.keyboardService?.registerInterceptor` and consulted
before `onDelete` runs. It is published API, so nothing is forked and no
service is replaced ([ADR-0006](../../../doc/adr/0006-appflowy-editor-stays.md)).
Anything that has to answer a delete needs both halves, or it works on a
desktop and silently does nothing on the device the app ships to.

### The keyboard service's `GlobalKey` belongs to the `EditorState`

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/marker_typing.dart
```

`EditorState` owns an `EditorService`, and the keyboard service is reached
through a `GlobalKey` on it. Two things follow. The key resolves to nothing
until the editor has been laid out, so a registration attempted when the
screen opens finds no service at all. And a version arriving under a live
editor replaces the whole state
([ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md)),
which mints a fresh key, disposes the old keyboard service widget and builds
a new one with an **empty** interceptor list — so a registration done once
is silently gone from then on.

`MarkerTyping` registers at the moment it arms a pending edit, which is the
one moment both are answered: the user has just typed into this editor, so
its service exists and is the current one. The failure this avoids is the
nastiest shape available — the backspace rule passes on a fresh note, keeps
passing in every widget test, and stops working on a phone after a remote
version lands.

## The editor's bottom bar, and its deliberate placeholders

`EditorBottomBar` is the frame the rest of the editor work hangs on: add,
colour, markup, undo, redo and more, left to right, with three bottom sheets
behind them. Some of what it offers does not exist yet — a drawing and a
recording behind the plus, search / copy / send behind the more button — and
each of those opens one plain
`showNotYetImplementedDialog` rather than being absent. **That is the
deliverable, not a shortcut**: the shape of the editor is decided once, and
each entry is wired by the task that builds its feature. What leads somewhere
today: the palette, labels, to the existing labels screen, delete,
checkboxes, and the two that put a picture on the note.

**Each sheet returns the choice; whoever holds what the choice needs decides
what it can do.** `showAddToNoteSheet` and `showNoteActionsSheet` pop with an
enum value the way `showSortOrderSheet` pops with a sort order, so "which of
these is built" is one exhaustive `switch` instead of five `Navigator` calls
spread through the sheet rows. The more button's switch is the bar's own,
because both of its live entries need only a route. The add sheet's is the
*screen's*: every live entry needs the session — checkboxes are a transaction
on the document, and a picture is a write against the note — and the bar is
built from facts precisely so a test can drive it without one. When a feature lands, the compiler names the
place to wire it. The palette is the one sheet that does not pop with an
answer, and for a reason of its own: it stays open and reports each tap, so
what it hands back is a callback rather than a return value.

**Colour goes through the bar the way delete does.** It carries the note's
current colour so the sheet opens on the right tile, and reports a choice
through `onColourChosen`; the screen wires that to `EditorSession.setColour`.
The bar writes nothing itself, which is what lets the same sheet serve a
selection over several notes later.

**Delete is the screen's, though the control is the bar's.** The bar reports
the choice through an `onDelete` callback and does none of it:
`NoteEditorScreen` asks the question, trashes the note through `NoteService`,
pops itself, and says so on the app's own `ScaffoldMessenger` — the root one,
so the notice outlives the pop and lands over the list, which is where the
user is by the time they decide they did not mean it. Its undo is a
`restore`, not an unwind: it clears the stamp and queues a snapshot of its
own, which is what carries the undo to the other devices. Nothing waits for
the server, because trashing is an ordinary edit
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)); the
note leaves the list on its own, since the query the list watches excludes
trashed notes. Where it goes is [`trash.md`](trash.md) — including what this
same bar offers once the note is there.

**It is confirmed even though it is reversible**, by `confirmTrashNote` in
the same file as the purge questions. The dialog names the account's
retention window, read from `SettingsService.current` at the moment of the
tap — a one-shot read, so unlike the trash banner it has no stream to follow.
The undo stays: the dialog catches a tap the user did not mean, the snackbar
catches a decision they change once the note is out of the list, and the
snackbar is the only one of the two that reaches a trash which has already
gone out to the other devices. The window, the navigator and the messenger
are all read before the first `await`, because the context they come from is
about to lose its route.

**The palette sheet applies live and stays open**, which is what Keep does
and what choosing a colour actually is: a comparison. A sheet that popped on
the first tap would make the user reopen it to see the next colour against
the note. `showNoteColourSheet` therefore reports every tap through an
`onChosen` callback instead of popping with an answer, and holds the ticked
tile itself so the tick moves without waiting for the note to come back
through the database — which the sheet does not read, because it is meant to
serve `F023`'s selection over several notes as well as one note's editor. It
takes the current colour and reports a choice; that is its whole contract.

It offers Default and Keep's eleven. The tiles are painted in the brightness
the app is in, so each one shows what the note will look like, and what a tap
reports is always the light hex — the colour's identity rather than its
rendering
([ADR-0033](../../../doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md)).
The tick is matched case-insensitively, so a note imported with a lower-case
hex shows as wearing that swatch instead of inviting the user to "fix" a
colour that is already right. Every tile carries its name as a tooltip and a
semantics label: what it says, it says in colour, and a colour is not
something every user can read.

**The app bar keeps pin and archive**, and nothing else. Undo,
redo and labels used to sit there and are now the bar's, because one screen
offering two controls for one action is worse than either alone; the menu
that manages the checkboxes left for the title's own corner, because it acts
on the note's content rather than on the note as a record
([above](#the-title-carries-the-controls-that-act-on-it)). Undo and redo appear
as a pair once there is any history and are otherwise absent: `canRedo` is
only ever true directly after an undo, so showing each with its own stack
would shift the rest of the bar sideways on every undo and redo.

**Read-only reaches the bar too.** A note this device may not write hides
undo and redo — undoing writes the document back — and disables markup and
the more sheet's two writing entries, delete and labels. Trashing is one of
them because it queues the same snapshot a pin does, so offering it would
put a row behind the gate and make read-only a lie. Which entries those are
is `NoteAction`'s own property rather than a list the sheet keeps, since it
changes as each feature lands — and the same rule now greys **Take photo**
and **Add image**, which put a reference on the record. The two remaining
placeholders stay offered, because they write nothing on any note. Markup is *disabled* rather than hidden, unlike
undo and redo:
those come and go with the history, while formatting is offered on every
note, so a greyed control is how the bar says "here, but not on this one".

**In the trash, a greyed control answers a tap.** Pin and archive in the app
bar, and add, colour and formatting in the strip, each wrap in
`SayWhyDisabled` and raise the same notice a tap in the body raises, with the
same `Restore` on it — a disabled `IconButton` has `onPressed: null` and no
recognisers at all, so without the wrapper the tap dies where it lands, and
the screen stayed silent for exactly the taps that were most deliberate. The
wrapper is a `GestureDetector` rather than a `Listener`, unlike the notice
over the body: there is no arena to lose here, and `HitTestBehavior.opaque`
catches the tap over the button's padding too. It is excluded from semantics,
because the control is disabled and has to go on saying so. The callback
travels on `TrashActions`, so "trashed" and "here is what to say" cannot be
passed separately.

The more button is left out of it, and must be: it is the way out of the
trash. A note frozen by sync is left out of it too — the attention strip above
the note already says why, and there is no `Restore` for "wait for sync", so a
notice would repeat the strip and end in a dead end.

**The chrome is on the controls, not on the strip.** Neither row is a
`BottomAppBar` any more: the strip paints nothing and each control carries
its own background — a circle on the action row, a rounded rectangle at
radius 12 in the app bar. Once the strip floats above the keyboard, a filled
bar is a band of colour between the note and the keyboard and the controls
in it read as part of the band; a filled control reads as a thing to press.
**One fill for everything that is filled**, and `AppTheme.controlSurface` is
it: the app bar's rounded actions, the strip's circles and a style toggle
that is on. The difference between them is *when* the fill is painted and
what shape it takes, never which colour. Neutral
(`surfaceContainerHighest` on `onSurface`) rather than `secondaryContainer`,
because the seed of this app *is* amber: the accent on every control would
say nothing, and the markup row's toggles would be left no colour to say
"on" with.

**On a coloured note that fill is a step off the note instead**
(`NotePalette.controlSurfaceOf`), because the whole screen is wearing the
note and nine grey pills on green is the app's colour showing through the
note's. The lit style toggle takes it too, though Keep draws a fixed neutral
there: measured against this palette, `surfaceContainerHighest` sits inside
the invisible band of Fog, Blossom and Clay in light and of Dusk in dark, so
a fixed neutral would leave "on" unsayable on four of the eleven. The two
rows are alternatives and never on screen together, so an action and a lit
toggle sharing one fill is not something that can be seen at once.

**Disabled loses its contrast, and loses its fill only where the fill is not
derived from what is behind it.** Material's default is `onSurface` at 38%
over 12%, and 38% clears 4.5:1 in neither brightness; here the icon steps
down one role instead. `test/core/control_chrome_contrast_test.dart` computes
every pair in both schemes. That test exists because `outline` is the obvious
role for a dimmed icon and lands at 4.05:1 on `surfaceContainerLow` in light,
which nothing but arithmetic would have caught.

On an uncoloured note the fill goes altogether, so the control visibly stops
looking pressable — *nothing*, rather than a colour near the surface, and the
difference is not cosmetic: the strip under these controls paints two
different surfaces depending on where the note is scrolled, so any fixed
near-surface fill is the wrong one half the time, and a disabled control
filled lighter than a painted strip is the brightest thing in the row. On a
coloured note neither of those is true — the strip is only ever the note, and
the fill is a step off it — so the pill stays and only the glyph fades, which
is how Keep draws it. The dimmed glyph is not held to 4.5:1 there: WCAG
exempts an inactive component, and the measured worst is 3.95 in light and
3.45 in dark.

**The shapes come from four `IconButtonThemeData` builders in
`app_theme.dart`, and never from `ThemeData`.** A global `iconButtonTheme`
would fill every icon button in the app — the drawer, the list, settings —
so each of the places wraps its own controls in an `IconButtonTheme`. Each
builder takes the note's colour as a parameter, and it travels down the tree
as one: a scoped `Theme` carrying the colour is what
[ADR-0033](../../../doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md)
rejected by name, because it would recolour every dialog and sheet the editor
opens, the palette included.
`IconButtonTheme` beats the `IconTheme` an `AppBar` installs
(`material/icon_button.dart`, `themeStyleOf`), which is what lets the app
bar's two actions carry an explicit foreground from inside one.

**Deleting the `BottomAppBar` deleted its `SafeArea` with it**, and that one
is `B014`'s rather than decoration — it is what holds the row clear of the
gesture inset while the keyboard is down. Both rows put it back explicitly.
Its 80dp fixed height was *not* put back: the strip is as tall as its
buttons (64dp), and every dp it gives up is a line of note.

### A `Scaffold` never lifts its `bottomNavigationBar` over the keyboard

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

The neighbouring trap is why that is easy to get backwards. The body is inset
by the keyboard and has `viewInsets` *removed* from its `MediaQuery`; the
bottom slot is inset by nothing and keeps `viewInsets` intact
(`_addIfNonNull`, `removeBottomInset` defaults to false). So the two slots
need opposite treatment: down in the body ask the view, up in the slot ask
the `MediaQuery` — and the slot has to ask, because `_ScaffoldLayout`
positions it at `size.height - bottomWidgetsHeight` and reads the keyboard
only for the body and the FAB. Padding the widget in the slot by
`viewInsets.bottom` is the whole fix, and the half that is easy to delete by
accident is the second one: the Scaffold measures the *padded* child, so
`bottomWidgetsHeight` grows by the keyboard too, and
`contentBottom = height - max(viewInsets.bottom, bottomWidgetsHeight)` pulls
the body's bottom up to where the strip starts. Without it the strip would be
lifted onto the keyboard and would cover the last lines of the body —
including the line being typed (`B014`).

### An uncoloured bar paints a surface exactly while the note runs under it

One rule read from both ends of one scroll view: a bar paints nothing at the
edge it is joined to, and `AppTheme.barSurface` the moment the note runs past
it. A note short enough not to scroll leaves both bars bare, which is what
stops one note from looking like three stacked panels.

**A coloured note has no bar surface at all**, and that is the whole of the
rule there. The screen wears the note's surface — body, app bar and bottom
strip — the way Keep does, rather than a coloured panel between two grey
bars; the colour is resolved once in `_buildScreen` and handed to the
`Scaffold` and to every control group, so they cannot disagree about it. Both
bars then paint `Colors.transparent` in *either* scroll state, so what shows
through them is whatever the screen behind is painting. Default and a value
this build cannot read are the same thing here — no colour — and the
uncoloured rule above applies unchanged.

**The bars gave up their step because there was only one to spend.** `F048`
and `F056` took it off the note's colour, and the arithmetic says three
visible surfaces do not fit: `onSurface` over a 0.07 blend reads 4.545:1 on
Fog in dark and 0.08 drops it under 4.5, while halving the blend to 0.035
leaves Peach's step below the gap this project already calls invisible. So
the rung moved onto the controls (`NotePalette.controlSurfaceOf`, same
formula, same 0.07), which is also what Keep's own screenshots show: a
coloured note's bars wear the colour flat and only the controls step above
it. The transparency rather than the colour itself is deliberate — a bar
painting an opaque step could not show a background image through, and Keep's
does.

It costs nothing on screen today: `Scaffold` wraps its whole layout, `appBar`
and `bottomNavigationBar` included, in a `Material` of its `backgroundColor`
(`material/scaffold.dart`), which `_buildScreen` already sets to the note's
colour. A widget test therefore has to hold *both* halves — the screen paints
the colour and neither bar paints over it — because a transparent bar over a
screen painting nothing is a black band that either check alone would pass
for.

`controlSurfaceOf` blends the colour toward `onSurface` at 0.07. One
expression for both brightnesses, and it is right in both because `onSurface`
is dark in the light scheme and light in the dark one — so it darkens the
step in light and lifts it in dark, which is the direction Material states
elevation in each. **The alpha is a ceiling rather than a taste**: the glyph
on that control is `onSurface` over it, and 0.07 is the largest step that
keeps all eleven clear of 4.5:1 in dark. Fog is the binding one, at 4.54:1;
0.08 drops it to 4.46. What it buys is a step of the same order as the
uncoloured one — 1.13–1.15 against 1.16 in light, 1.14–1.20 against 1.28 in
dark — and `control_chrome_contrast_test.dart` holds both halves of that.

**The role is `surfaceContainerHigh`, and the token it ought to be is
`surfaceContainerLow`.** A bar over content is the layer a *filled* chip sits
on, and that is what a filled chip resolves — but on this app's amber seed it
lands three values off `surface` in light, and a band nobody can see is a
band that says nothing. `surfaceContainerHigh` is the largest step available
that still leaves an enabled control's `surfaceContainerHighest` fill above
it, so the ladder stays in order: the note, a bar over it, the controls on
that bar. Google Keep spends about the same step on the same statement.

Material says half of this already and nothing of the other half.
`AppBar` resolves `WidgetState.scrolledUnder` for itself, so the top only
needs its colour replaced — `AppTheme.editorAppBarBackground` is a
`WidgetStateColor`, which is the hook `AppBar` reaches for before falling
back to its own `surfaceContainer`. There is no equivalent for a bar at the
far end, so `_StripSurface` paints the bottom from a flag the screen keeps.
It wraps the rows *outside* their `SafeArea`, so the colour reaches the
screen edge instead of stopping short of the gesture inset.

**One role is not enough on its own, and this is the part that bit us.** The
app bar also raises itself to elevation 3 under a scroll, and `Material`
blends `surfaceTintColor` in at whatever elevation it is given — so the two
bars wore the same role and painted visibly different colours, the top a
tinted `barSurface` and the bottom the plain one. `scrolledUnderElevation: 0`
is what makes them match. A widget test reading `Material.color` cannot see
this; the test reads what `ElevationOverlay.applySurfaceTint` produces
instead.

Both are scoped to this screen. The notes list, labels and settings keep
Flutter's defaults; nothing has been decided about how they should look.

**Where the flag comes from, and the part that is easy to get wrong.** The
body is one `AppFlowyEditor`, and its scroll view is a
`ScrollablePositionedList` vendored inside the package, which keeps its
`ScrollController` private — so there is nothing to attach to and
`_NoteScroll` reads `extentAfter` off the notifications instead. That
list's viewport is unbounded and reports an *estimated* total extent, but
the estimate is exact at the ends, which is the only place this is read.

`_NoteScroll` listens for **two** notifications and the second is the
load-bearing one: `ScrollNotification` fires when something scrolls, and
`ScrollMetricsNotification` fires when the metrics change without one — the
keyboard opening, or the note growing a line under the caret. A scroll-only
signal goes stale exactly while the user is typing, which is when the strip
matters most.

The same widget carries the note's vertical scrollbar, because it is the
same question — how far through the note the reader is — and because the
scrollbar has no controller to attach to either. Both halves live in one
place so they cannot disagree.

The bar takes facts (`canUndo`, `lastEditedAt`, callbacks) rather than the
`EditorSession` that has them, so it can be driven from a widget test without
a session, a database and a sync module behind it. The more sheet's title is
`relativeTime` over the note's `updatedAt` — the same phrasing sync uses for
its last successful sync, so the app has one way of saying how long ago
something happened.

**The strip rides the keyboard, and the `Scaffold` will not do that for
it.** Whichever row is in it, the strip is padded at the bottom by
`MediaQuery.viewInsetsOf(context).bottom` (`_AboveTheKeyboard`), because a
`bottomNavigationBar` is otherwise positioned against the Scaffold's own
bottom edge and renders *behind* the keyboard — unreachable on the one
screen where the keyboard is up the whole time. The padding is doing two
jobs, and losing either is a bug: the Scaffold measures the padded child, so
the same value that lifts the strip is what makes the body stop where the
strip begins instead of running on behind it, which is what keeps the line
being typed visible. It only works while the strip is in the Scaffold's
slot; moving it into `body` loses the inset with it. What this cannot fix is
the last frame or two of the IME animation — the system's keyboard surface
leads the insets the app is told about, so on the way down a thin band of
background trails the keyboard for ~2 frames and on the way up the strip's
lower edge is briefly behind it (`B014`).

### The markup row is a peer of the bar, not a mode inside it

The underlined-A button replaces the bar with `MarkupToolbar`: H1, H2, Aa,
bold, italic, underline and clear formatting, scrolling horizontally, with a
close button pinned on the right that does not scroll — a control the user
has to scroll to in order to get back out is a trap.

**Here a fill means "on", which is why this row is the exception.** The six
style toggles carry nothing while off — the editor's own surface shows
through — and `secondaryContainer` while on, in the same rounded rectangle
the app bar uses. `IconButton` puts `WidgetState.selected` in the state set
from `isSelected`, so the toggles reach that row of the table without any of
them knowing about it. Pin and archive deliberately do *not* take an
`isSelected`: their state is already in the glyph and in the tooltip, and a
third signal would put the accent in the app bar, where the accent means
nothing.

**Clear formatting and close flash instead of filling.** Neither has an
on-state, so a permanent fill would read as a style stuck on — but bare with
no acknowledgement would make them the only two controls on the screen that
answer a press with nothing, and clear-formatting on an unformatted
selection changes nothing else to answer with. `_FlashOnPress` shows the
same fill a live toggle wears for 80ms, drops it for 60ms, twice, and ends
bare. Two rather than one, because one is indistinguishable from a toggle
that turned on and straight off again. The action runs at the moment of the
press and the animation runs beside it; a second press restarts the flash
rather than queueing one. Material's ripple stays — it starts on touch-down
and reports *where* the finger landed, which is a different statement.

Two things about that are worth knowing before touching it. The steps land
hard with nothing asked of Material: `_MaterialInterior` tweens elevation,
shadow, tint and shape over `ButtonStyle.animationDuration` but takes its
*colour* straight from the widget, so there is no 200ms fade to turn off.
And the controller rests at `value: 1`, the *end* of its `TweenSequence`,
because a sequence evaluates to its first value at 0 — resting there would
leave both buttons filled for their whole life.

**The row says where its own edges are.** Two marks, and they are
deliberately different marks because they say different things. A 24dp
hairline in `outlineVariant` between `Aa` and bold separates the two
questions the row answers — what this paragraph is, and what this run of
characters is. At the right end, where the controls pass under the pinned
close button, `_ScrolledUnderEdge` draws a 6dp gradient over the row's own
last pixels, full height, so the two marks are not read as saying the same
thing.

**The close button wears no fill of its own.** It is pinned outside the
scroll view — a control you have to scroll to in order to get back out is a
trap — but a permanent fill on it, in a row where a fill means a style is on,
would read as a style stuck on. The edge is the whole affordance and goes
when it stops being true: an edge that marks nothing claims there is more to
see. Neither mark takes any horizontal space, so once the row is scrolled to
its end the gap before the close button is the gap every other pair of
controls has. A plain fading `Scrollbar` covers the rest.

**Light casts a shadow and dark cannot.** Black over a dark bar is nothing at
all, so `AppTheme.scrolledUnderEdge` darkens in light and lifts in dark —
which is not a workaround but how Material states elevation in dark to begin
with. Both ends of the gradient carry the same channels, so the fade goes to
transparent rather than through grey.

**`_BlockStyleButton` colours its own label**, and has to. Its "icon" is
`Text('H1')`, and an `IconButton` states its foreground on an `IconTheme` a
`Text` never reads while setting no text style at all. Those three labels
follow the same role as the icons beside them — one role, in both states,
because the fill is now the whole of what "on" says; a widget test compares
them directly, because the only other thing that would notice them drifting
is an eye.

**`NoteEditorScreen` chooses which of the two fills the strip.** The two rows
share the strip and nothing else, and the screen already holds the other half
of the decision: `readOnly`, resolved once at the top from
`attentionFor(status, noteId)`. Because the choice reads `_formatting &&
!readOnly`, a note frozen by sync *while the markup row is open* falls back
to the action bar rather than leaving live formatting controls over a
document that would refuse them.

### Formatting belongs to the body, and the bar says so

The row formats the body and only the body. A note's title is one plain
string on the record — neither Keep nor this app has ever offered markup in
it — so the underlined-**A** button is live **exactly while the note's caret
is in the body**, and greyed otherwise: while the caret is in the title, and
on a note just opened to be read, where there is no caret anywhere. The bar
takes that as `canFormat`, a third reason beside `readOnly` and the trash
rather than a rewrite of either; those two are about the note refusing
writes, this one is about where the user is in it.

**Greyed in place, never hidden.** The row would jump sideways every time the
title was tapped. Keep greys its own underlined **A** for this case and
leaves it where it is, which is the same answer `_MarkupButton` already gave
for a note this device may not write.

**One caret, not two, in both directions.** The title taking focus takes the
note's caret with it: `_onTitleFocusChanged` closes the strip and then clears
`editorState.selection`. That is the half that makes this a defect rather
than only a button that misbehaved — `MarkupToolbar`'s buttons act on the
selection AppFlowy keeps on the `EditorState`, not on whatever has focus, so
a caret left behind in the body meant **B** bolded a run the user was no
longer looking at, off screen and silently. Moving the caret back into the
body makes the button live again and does *not* reopen the strip: the user
closed nothing and asked for nothing.

The other direction is `_onBodyCaretChanged`, a listener on
`selectionNotifier`: a selection arriving while the title holds focus hands
focus — and the IME with it — to the editor. Without it the rule ran one way
only, and the title went on painting a cursor beside the body's
([above](#appflowy-hands-focus-to-itself-for-one-class-of-caret-move-only)).
The guard is what makes the listener inert everywhere else and a loop
impossible: once focus has moved, the title no longer holds it. It follows
the session's `EditorState` rather than being registered once, because a
version arriving from the account replaces that object entirely
([ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md)).

**A note that refuses edits is untouched by the hand-off.** Such a note is
built with `disableKeyboardService: true`, so no `KeyboardServiceWidget` is
built and `editorState.service.keyboardService` is null — the listener has
nothing to hand the caret to and the title keeps its focus, exactly as it did
before the rule ran both ways. Whether such a note should take a caret at all
is `B030`'s.

**So `_titleFocus.hasFocus` alone answers "is the caret in the title".** The
node is kept honest at both ends, so nothing on this screen pairs it with a
second reader; the clear button over the title is the control that used to
([above](#the-title-carries-the-controls-that-act-on-it)).

The caret is cleared through `selectionExtraInfo`, with
`selectionExtraInfoDoNotAttachTextService: true` set immediately before the
assignment. That key makes the keyboard service's `_onSelectionChanged`
return at its first line, before it reaches `textInputService.close()`, so
clearing the body's caret does not close the IME the title is at that moment
attaching its own. It is public API, exported from `editor_state.dart`.

**It does not always clear itself.** Every `updateSelectionWithReason` —
which is what a tap in the body goes through — assigns `selectionExtraInfo`
from its own `extraInfo` argument, so the ordinary route out of the title
takes the key with it. The plain setter does not, and neither does a
transaction carrying no `extraInfo` of its own, which is how the key outlives
the caret move that set it
([above](#selectionextrainfo-outlives-the-caret-move-that-set-it)).

`updateSelectionWithReason` is *not* what does the clearing, deliberately.
The future it returns only ever completes for `SelectionUpdateReason.uiEvent`
(`editor_state.dart`), so an awaited call with the default reason never
returns. Two plain assignments have no future to get wrong.

The strip's `ListenableBuilder` therefore listens to `document.root` and
`selectionNotifier` merged, so the bar redraws in the frame the caret moves.
`document.root` already fires on every keystroke, so the second listenable
adds no new cost class.

**A version arriving from the account greys the button.** ADR-0030 replaces
the whole `EditorState`, and the new one has no selection — so formatting
goes grey until the body is tapped again. That is correct under the rule
rather than collateral: there is no caret.

**A note that refuses edits is not carved out of the title's half of this.**
The title clears the caret on every note, including a read-only one, and
there is deliberately no `readOnly` branch here — the other half is inert
there for a reason of its own, above. `B030` owns whether such a note should
have had a caret at all; a third behaviour added here would be one more thing
for it to unpick. Nor does the greyed button say anything when pressed: the
goal is that nothing opens, and a note frozen by sync is already silent for
the same reason — there is nothing the user could do that a notice would
offer. In the trash it still answers, because `SayWhyDisabled` wraps the
control and that is the trash's notice rather than formatting's.

#### The editor's focus node covers the title too

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

`AppFlowyEditor` renders its `header` **inside** its `KeyboardServiceWidget`,
so the title's `TextField` is a descendant of the editor's focus node — and
`FocusNode.hasFocus` is true for a node *or any of its descendants*. When the
title takes the caret, that node still reports focus,
`KeyboardServiceWidgetState._onFocusChanged` finds nothing to do and returns,
and the selection it holds survives with the caret visibly in the other
field.

So the editor's own focus cannot tell the two fields apart, and watching it
is not an option however it is watched. The screen owns a `FocusNode` for the
title instead, passed down to `_Header`; it is read and never driven — what
moves focus off it hands focus to the *editor's* node through the published
keyboard service, so no `requestFocus()` on a node of the screen's own
appears in `note_editor/` and none of what `autoFocus` gives for free is
rebuilt by hand.

The same subtree is why the tap reaches the field at all: `IgnoreEditorSelectionGesture`
wraps the header in `page_block_component.dart`, so a tap on the title is not
read as a gesture on the document.

**`TextMarkup` (`notes/domain/`) holds the rules; the widgets hold none.** It
wraps one `EditorState` and answers, per style, "is this on the selection"
and "apply it". It is built per frame from `session.editorState` and holds
nothing, which is what makes it correct when a version arriving from the
account replaces that state entirely. It is deliberately *not* on
`EditorSession`: that class owns a lifetime — open, watch, persist, dispose —
and seven more methods about text styling would be a second job in it.

Everything in the row is AppFlowy's own
([ADR-0006](../../../doc/adr/0006-appflowy-editor-stays.md)):
`formatNode` with a `heading`/`paragraph` node type for the block styles,
`toggleAttribute` for the character styles, and `formatDelta` with `null`
values to clear them — null rather than `false` because `composeAttributes`
drops null keys, so the delta ends up with no mention of the style instead of
a stored `bold: false` it carries around forever. No node type and no
attribute is introduced here.

Three rules are ours rather than the editor's, and each is a decision:

- **Pressing the block style a line already has returns it to body**, so H1
  is a switch rather than a one-way door. AppFlowy's own heading control
  behaves this way.
- **A press that would change nothing writes nothing.** Every applied
  transaction is a stored document, a queued snapshot and a sync, so "Aa" on
  a paragraph must not queue a version of an unchanged note.
- **A button shows what pressing it would turn off.** Over a range that is
  "the whole selection carries it". Under a caret it is the pending toggle if
  there is one and otherwise the style of the character just before — the
  same rule `toggleAttribute` uses to decide what the press does, so the
  button and its effect can never disagree.

**The row lives outside the editor, and that is load-bearing.** AppFlowy's
keyboard service clears the selection when its focus node loses focus
(`keyboard_service_widget.dart`), so a control that took focus on tap would
format nothing at all. Material buttons do not request focus on a touch tap,
so this works — but it works by a property of Flutter's buttons rather than
by anything the toolbar does, which is why
`markup_toolbar_test.dart` mounts a real editor, focuses it, and taps a
button to keep the property honest.

The row rebuilds from `selectionNotifier` and `toggledStyleNotifier` merged.
The first is enough for most of it: `PropertyValueNotifier` fires on every
assignment rather than only on a change, and `EditorState.apply` ends by
assigning the selection — so every transaction redraws the row. The second is
for the caret case, where nothing about the document changed and the only
news is what the next keystroke will carry.

## Checkboxes are a mode over the note, not a kind of note

Settled in
[ADR-0007](../../../doc/adr/0007-checklists-are-a-view.md): one note kind,
one document, a rendering mode on top. `ChecklistView`
(`notes/domain/checklist_view.dart`) is that mode's rules — what it is, what
a line is, and the commands that change it — built per frame from the
session's `EditorState` the way `TextMarkup` is, holding no state of its own.

**The box is additive.** A line keeps its own block type and its own
rendering and gains a box in front of it: an H1 line stays H1-sized with a
box, a bulleted line keeps its bullet, and inline bold survives the toggle in
both directions. Nothing converts to AppFlowy's `todo_list` node — that node
replaces the line's block type, which is exactly the behaviour Keep does not
have — and it is not used anywhere in this client.

**Four attributes carry the whole feature, all inside the document.**
`checkboxes` on the document root says the mode is on; `checked` on a line
says that line is ticked; `indent` says it is nested one level under the line
above; and `order` is its place in the note's own order. Each is *absent*
rather than false or zero when it has nothing to say, so an untouched note
carries no mention of any of them. `Document.update` special-cases the empty
path, so setting the root's attribute is an ordinary, undoable, persisted
transaction, and `Node.toJson` emits `data` for any node with attributes — so
all four round-trip through `content_json` untouched. There is no wire change,
no schema change and nothing a blind server could read
([ADR-0001](../../../doc/adr/0001-server-never-reads-note-content.md),
[ADR-0011](../../../doc/adr/0011-one-snapshot-per-note.md)).

**A line is a node that carries a delta**, at any depth. A divider and an
image have none: there is nothing on them to tick off, and they get no box.

**Where the mode is switched from is not where it is managed from.** The add
sheet's `Checkboxes` entry turns it on and then disappears — there is nothing
left for it to do — and a `ChecklistMenu` appears at the title's top-right
corner ([above](#the-title-carries-the-controls-that-act-on-it)), carrying
`Hide checkboxes` always and `Uncheck all items` and `Delete checked items`
while at least one line is ticked. Its glyph is the same `more_vert` the
bottom strip's overflow wears: two identical glyphs read as one control that
moved only while both are chrome at opposite ends of one screen, and this one
is on the note, where a picture of a checklist over a list of checkboxes says
nothing the note is not already showing. Absent and greyed answer two different
questions and are not interchangeable: the add sheet's entry is *absent*
while the mode is on, and *greyed* on a note this device may not write. Google
Keep splits the two controls the same way.

**Hiding a list that has ticks in it asks first.** `Delete checked items?`,
with `Delete` and `Keep`; dismissing it cancels the hide and changes nothing
at all. The other two commands ask nothing — each is one undoable transaction
and the bar at the other end of the note offers the undo. **Nothing about the
mode survives hiding**: not the ticks, not the nesting, not the order, so
showing the boxes again gives every line an empty box at level zero, which is
what Keep does. What hiding does *not* do is put the lines back — every line
stays where the sinking left it, because the order the reader last saw is the
order they keep.

**Each command is one transaction, so one undo takes all of it back** —
including the delete, which drops the ticked lines and clears the root flag
together. Each is also a no-op when it would change nothing, the rule
`TextMarkup` already follows: an idle press must not queue a snapshot of an
unchanged note. A delete that would empty the note leaves one empty line
behind only where the note will not be showing its boxes afterwards
([below](#a-note-keeps-a-line-unless-it-is-showing-its-checkboxes)).

**A ticked line is struck and dimmed, and those are two mechanisms because
they answer two questions.** The stroke is a text decoration set through
`configuration.textStyle`, so it follows the words: it ends where the text
ends rather than at the note's right edge, and it repeats on every visual
line of an item that wraps. It reaches a list marker for free, because
AppFlowy draws the bullet and the number with that very style. The dim is an
`Opacity` over the whole row, through `AppFlowyEditor`'s `blockWrapper`, so
the box and the marker step back with the words — a ticked item with a
full-strength checkbox beside faded words reads as half switched off. Setting
a colour in the text style *as well* would dim the text twice, which is why
that style carries the decoration and nothing else.

**Every struck line is struck at the same weight.** `decorationThickness` is
a multiplier over the thickness the font strikes at, and that is proportional
to the font size — so an untouched H1 would be struck at 28/16 of a body
line's weight, and Keep strikes a heading no harder than a sentence. Pinning
the multiplier to the ratio of the two sizes makes the painted stroke
constant. It is why `note_editor_style.dart` supplies the heading's
`textStyleBuilder` at all: the sizes have to come from one table, and the one
it passes carries exactly AppFlowy's own numbers. It is a move, not a
restyle — nothing about how a heading looks may change.

**A line typed with a dash keeps its dash while the boxes are on.** Keep does
not turn `- `, `* ` or `1. ` into a list inside a checklist, so those three
conversions are wrapped in an event that answers false while the mode is
showing and delegates otherwise — wrapped rather than filtered out, so the
answer follows the mode without the editor being rebuilt when it flips. With
the boxes off they convert as they always did.

**A boxed line stands in a row, and the row is what gives the box air.**
Google Keep's checklist item is 48dp: the box in it is an 18dp square inside
a 24dp icon box, and the line of text beside it is 20dp — so what keeps a run
of ticked items from reading as a stack of touching boxes is the row and not
a small box. `noteBoxedLineMinHeight` states it, in `note_text_styles.dart`
beside the three figures the gutter is built from, and `noteLineWrapper`
applies it: at least 48, the line's content centred while it is shorter than
that, and growing with its text past it. It goes on the wrapper rather than
inside the gutter because the gutter rides in the block's own
`actionTrailingBuilder` slot — a minimum set there would move the box and
leave the line where it was. A line the mode gives no box gets no row either,
or the blank a delta-less node draws would become a 48dp gap.

That is also what makes the two controls legal at 24dp each. They used to be
sized to the line's own box, which kept a 20dp glyph from ever heightening a
line; Keep's glyph is *taller* than its line of text, so each control is now
sized to its own glyph and the row is what absorbs the difference. Below the
row the difference is invisible — a one-line item is centred in 48 either
way — and above it, a line that wraps past 48 is taller than either control
and the question does not arise.

**The gutter's columns are Keep's, and the card scales them.** From the
note's own 16dp inset: a 24dp handle, 16 to the box, a 24dp box, 12 to the
words — 92dp to a checklist line's first letter, against Keep's ~94, the two
dp being this app's inset against Keep's ~18. One level of nesting is the box
column plus its gap, so a nested line's box lands exactly where its parent's
words begin. The three shared figures live in `note_text_styles.dart` because
a card renders what the editor renders at its own size: `noteScaledToBody`
answers each of them at `bodyMedium`, so changing one of them changes the
notes list too — which is the point of their being there.

**The row is the one checklist figure a card does not take.** Keep stands a
card's items 21.33dp apart where it gives them 48dp in the note — nine
consecutive items measured flat at 64px on the same S23 frame — so
`note_preview_plan.dart` floors a preview row at its own box and not at
`noteBoxedLineMinHeight`. The row exists to make a control pressable and a
card has no controls on it (`F050`); scaling it there made a checklist card
more than twice as tall per item as the same words as plain text, which is
what a by-hand pass against Keep's own list caught.

**A new line starts unticked**, and needs nothing to make it so.
`insertNewLine` builds a fresh paragraph node carrying the sliced delta and,
at most, the line's text direction; the two list continuations rebuild *that*
node rather than the source line, so the block type carries forward and no
attribute of the line above does.

### The always-visible slot in front of a block is `actionTrailingBuilder`

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

Every text-bearing block component ends by wrapping itself in a
`BlockComponentActionWrapper` when `showActions` is true, and that wrapper
lays out `Row[ actionBuilder slot, actionTrailingBuilder, Expanded(content) ]`.
The two slots are not equivalent: the **first is hover-gated** by a
`Visibility` driven by a `MouseRegion`, so anything put there is invisible
until a pointer enters the line — which on a phone is never. The trailing
builder is rendered unconditionally. A checkbox in the obvious-looking slot
would pass every desktop check and ship a note with no boxes on it. The
hover-gated slot is empty and stays empty: the drag handle joined the box in
the trailing slot rather than taking the one beside it, which is what makes
the two a single gutter ("A checklist line is dragged by its handle").

### A `blockWrapper` is applied outside the block's own `Consumer`

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

`AppFlowyEditor`'s `blockWrapper` looks like a per-block wrapper and is not
rebuilt like one. `PageBlockComponent` calls `renderer.build` and then wraps
the result, so the wrapper's own widget is built by the *page*, while
`BlockComponentContainer` puts the `ChangeNotifierProvider<Node>` and its
`Consumer` *inside* what it wrapped. Updating an attribute on a line notifies
that line and nothing else, so the block repaints and the wrapper keeps
whatever it decided last time the page was built. Anything put in this wrapper
needs a listenable of its own, or it will be right on first paint and wrong
forever after.

The dim over a ticked line listens to the node, which is enough for something
about *that* line. The rest of what the wrapper draws is not: which line the
checked section's header belongs above, and which lines are given a copy of
their parent, are answers about the whole note, and a tick notifies one line.
So the wrapper listens to the node **and** to `CheckedSection`, which
re-notifies on every transaction and holds the fold.

### AppFlowy's standard shortcuts make markup a note has no button for

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

`standardCharacterShortcutEvents` contains four events that convert a line
whose whole text is `[]`, `-[]`, `[x]` or `-[x]` into a `todo_list` node on
the next space, and they applied in this app until checkboxes were built —
`[ ] ` did nothing, because of the inner space, and `[] ` converted. Google
Keep leaves those characters as text, and this app's checkboxes are a mode
over the whole note rather than something a line opts into by being typed a
certain way.

**That was the first instance of a wider trap, and the wider one is what to
remember.** The whole packaged set makes markup this app offers no way to
remove: `> `, `---`, `# `, `` `code` ``, `**bold**`, `*italic*`,
`~~strike~~`, `[text](url)`, `--`, `=>` and the slash menu. And
`commandShortcutEvents` is worse, because **the editor falls back to
`standardCommandShortcutEvents` in full when it is passed none** — which is
how the todo toggle, highlight, strikethrough, code, the link menu, the
table commands, H3, indent and outdent reached a note for as long as nobody
passed a list. Both parameters are silently generous: what the editor is
handed is `noteCharacterShortcutEvents` and `noteCommandShortcutEvents`, and
omitting either restores AppFlowy's own
([`editor.md`](editor.md#what-a-note-may-carry-and-why-it-is-narrower-than-appflowys-default)).

### `ThemeData.textTheme` has no font sizes until `Theme.of` localises it

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

A `ThemeData` built by calling `AppTheme.light()` directly carries only the
typography's *colours*: `bodyLarge` comes back with a colour and a family and
**no `fontSize` and no `height`**. The geometry is merged in by `Theme.of`,
which localises the theme against the script — so the same call answers 16
and 1.5 inside a `MaterialApp` and null in a bare unit test. Anything that
reads a size off a theme therefore needs a fallback, and any *widget* test
that measures rendered text has to take its theme from a `BuildContext` or it
will lay the note out at Flutter's fallback size while the code around it
computes with the body's.

## A ticked item sinks, and nests one level

Google Keep, checked on 2026-08-21: a ticked item drops below the unticked
ones into a collapsible `N checked items` section, and an item can be nested
one level under the item above it — one level, and checkbox items only. This
is that, and the shape it takes is decided by two things the editor will not
let an embedder do.

**The view order has to be the document order.** `getNodeInOffset` resolves a
tap by binary-searching the root's children, and `SelectionServiceWidget` is
constructed by `AppFlowyEditor` itself — there is no seam to replace it
through, and [ADR-0006](../../../doc/adr/0006-appflowy-editor-stays.md) keeps
the editor. So **sinking is a real move of nodes**, not a rendering order over
an unchanged document.

**Nesting cannot be node depth.** A ticked child leaves its parent and lands
among the ticked lines, so it cannot be that parent's child in the tree — and
a heading and a quote do not render children at all, which under a mode that
boxes every line would swallow them silently. It is a flat `indent` attribute
on a line that is always a child of the root, which is Keep's own model.

**Which line a nested one belongs to is positional**, and nothing stores it:
a line's parent is the nearest unindented line before it *in the note's own
order*. No move has a parent link to maintain, no id has to be minted or kept
unique across a fork, and a deleted parent leaves nothing to repair — except
one case, which every command that could cause it does repair: a line left
nested under nothing is outdented, in the transaction that left it there.

**The note therefore carries a canonical order of its own.** "Its original
place" has to survive the sink, so each line takes a rank string —
`rankBetween`, the same function the notes list is ordered with — and the
document is kept sorted by *unticked before ticked, then by rank*. It is a
line attribute inside `content_json`, not a column a server orders by, so
[ADR-0015](../../../doc/adr/0015-ordering-via-rank-strings.md) is about
something else and the rebalance it records as unbuilt is not owed here: a
note has tens of lines, not thousands.

**Ranks are minted lazily and never eagerly.** Until the first line is ticked
the document order *is* the note's order, so showing the boxes still writes
one attribute and a note nobody has ticked a line in carries no ranks at all.
The first command that has to sort gives every rankless line one, in the same
transaction.

**Checking a parent checks its children, and unchecking it unchecks them**,
wherever they have got to — the family is read in the note's own order, so a
child that sank earlier is still found. Each of ticking, unticking, nesting,
outdenting and moving is **one transaction**, so one undo takes the change and
the move it caused back together, and each writes nothing at all when it would
change nothing.

**The checked section is drawn, not stored.** A header reading `N checked
items` stands above the first ticked line, and above a ticked line nested
under something a copy of its parent is drawn — unchecked, handle-less, and
answering no tap, because the line it copies is still up in the unticked list
where it can be ticked. One copy per parent: a second ticked child reads under
the one already standing above the first. Both rows ride **inside the wrapper
of the line they head** rather than as items of the page, because the editor
maps the scroll list's item indices onto the root's children one for one and
an extra item there degrades the caret. Both register a
`SelectionGestureInterceptor`, or a tap on either would land in the line
underneath.

**Collapsing is the screen's and never the note's.** It does not sync, it is
not undoable, and reopening the note shows the section expanded. A ticked line
under a collapsed section renders nothing — so it covers nothing, and the tap
that would have found it finds the unticked line the reader can actually see.

### The caret's hit-test binary-searches the root's children

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/checklist_order.dart
    - frontend/lib/notes/domain/checklist_view.dart
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

`EditorStateSelection.getNodeInOffset` walks `sortedNodes` with
`compare: (index, rect) => rect.bottom <= offset.dy`, and `getVisibleNodes`
above it indexes `document.root.children` by the scroll list's own item range.
Both are correct only while a child's rectangle rises with its index. A
rendering that sorted the ticked lines to the bottom of an unchanged document
would therefore put the caret in the wrong line on taps that miss every
rectangle — and the linear pass that runs first, matching a tap *inside* a
rectangle, is what hides it in the easy cases.

`SelectionServiceWidget` is built by `AppFlowyEditor` itself
(`service/editor.dart`) and is not a constructor parameter, so there is no
seam to replace it through. The order the reader sees has to be the order the
document holds, and that is why ticking a line moves nodes.

### A heading does not render its children

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

`NestedBlockComponentStatefulWidgetMixin` is mixed into the paragraph, the
bulleted list and the numbered list, and into nothing else. A heading builds
its own text and stops: nodes nested under it exist in the document,
round-trip through `content_json` and are never drawn. Under a mode that
gives *every* line a box — headings included — nesting expressed as node
depth would silently swallow whatever was put under one, which is half the
reason this feature's `indent` is an attribute instead.

The quote was the other half of this trap and a note can no longer hold one
([`editor.md`](editor.md#what-a-note-may-carry-and-why-it-is-narrower-than-appflowys-default)).
The heading is the half still standing, and it is enough on its own: of the
two block types a note may carry, one of them draws no children.

### The rank after a line is not the rank of the line after it

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/checklist_order.dart
```

`rankBetween` refuses a bound it cannot insert beneath — one ending in the
alphabet's lowest character — but it does **not** check that its two bounds
are the right way round. Handed a pair in the wrong order it answers a string
that is not between them at all, and the note comes out reordered on every
device it syncs to.

Which is a live risk exactly because the document order stops being the note's
order the moment something sinks: a line typed at the end of the unticked run
has a ticked line after it in the document whose rank may be far lower. So the
bound above a rankless line is *the smallest rank in the note that is above
the bound below it*, found by looking, and never the next line's.

## An item is taken away by its own control, and put back by a row

Holding backspace until a line joins the one above it is the general text
gesture, and it is wrong for a list of items: on a line with children it
merges rather than removes, and on a wrapped line it is a long hold with no
way to see when it is done. Google Keep answers with a control per line and
a row under the list, and this is that.

**The line the selection is confined to carries a cross at the note's right
edge, and no other line does.** Keep's items are separate text fields and a
selection cannot leave one; the nearest rule over a single document is
`selection.isSingle && selection.start.path == node.path`, so a caret and a
word selected inside one line both show the cross and a selection dragged
across two shows it nowhere.

**Every boxed line reserves the column whether or not it draws the glyph**,
which is the stance `NoteLineGutter` already takes for the handle at the
other end of the row: a control that came and went with the caret would
re-wrap the line it appeared on, on every tap. The cross stands in the row
`noteLineWrapper` draws around the block and not in the gutter — the gutter
rides in the block's `actionTrailingBuilder`, a slot *in front of* the
block, and nothing put there can reach the other end of the line.

**The selection is listened to in that control's own subtree and nowhere
else in the note's chrome** (`widgets/note_line_clear.dart`). `_NoteLine`
already rebuilds on the node and on the checked section; adding the caret
there would repaint every header, every drawn parent and every inset on the
note each time the caret moved a character.

**A clear takes what a tick carries.** `ChecklistOrder.groupOf` is the line
and every line nested under it in the note's own order, so clearing a parent
takes a child that has already sunk into the checked section with it, and a
nested line clears alone because one level is all there is. It is one
transaction — the orphan repair, the deletion and the re-sort together — so
one undo puts the family back whole, with its levels and its ticks. The
header over the checked section counts the survivors rather than a stored
number, so a ticked child taken away by its parent leaves no count behind.

**The caret lands where the reader is next going to type**: the start of the
line the cleared group read before it in the note's own order, the end of
the line before it where the group was last, and nowhere at all when no line
is left. The keyboard stays up, so clearing several items is a run of taps.

**The `+ List item` row is drawn, never a node.** Nothing about it reaches
`content_json`, sync or undo, it carries no box, no handle and no cross of
its own, and it cannot be cleared. Tapping it appends an empty unticked line
at the end of the unticked run and puts the caret in it. It writes no rank:
the line is inserted where it reads, right after the last unticked line the
document holds, and `ChecklistOrder` mints exactly that rank for it the
moment something has to sort — ranks in this feature are minted lazily and
never eagerly.

**It stands in three places, and two of them are a line's wrapper.** After
the last unticked line; above the checked section's header where the note
has no unticked line for it to follow, folded section included; and, where
the note holds no line at all, in the editor's footer, which is the one case
with no wrapper to ride. It is never an item of the page for the reason the
other drawn rows are not: the editor maps the scroll list's item indices
onto the root's children one for one, and a row inserted among them shifts
that window and degrades the caret.

**Both controls are absent on a note this device may not write and on a note
in the trash**, the way the drag handle is and unlike the checkbox, which is
present and inert. A control whose only purpose is to write is a control
that lies when it cannot. The cross keeps its column there, so the words do
not move when a note is trashed under the reader.

### A note keeps a line unless it is showing its checkboxes

The rule used to be that a note always keeps one line, because a document
with no nodes has nowhere for a cursor to go — which is the same reason
`EditorSession.open` seeds one paragraph into `Document.blank()`. Showing
the boxes gives the note somewhere else to type from, so the rule narrows
rather than goes:

```yaml
clear:                          may empty the note   # the row is on screen
deleteCheckedItems:             may empty the note   # the row is on screen
hide(deleteCheckedItems: true): keeps one empty line # it turns the mode off
                                                     # in the same transaction
```

`ChecklistView._delete` is where it is stated, once, and it takes the run it
is deleting and whether the note will be showing its boxes once the
transaction lands. Two commands that empty a checklist must not leave it in
two different states, which is why the sweep from the menu answers the same
way the cross does.

A zero-line document renders and is merely untappable, which is what the row
answers. Verified against `AppFlowyEditor` before any of this was built: the
page block's item count is `children.length` plus its header and its footer,
so both still render over an empty root, and the document round-trips
through `content_json` as `"children": []`.

### A touch in the editor's footer drops the note's caret

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/note_editor_screen.dart
```

`PageBlockComponent` wraps whatever is handed to `footer:` in
`IgnoreEditorSelectionGesture`, and that widget does two things, not one. The
`SelectionGestureInterceptor` it registers is the part that is documented by
its name; the part that is not is a `Listener` whose `onPointerDown` schedules
`editorState.updateSelectionWithReason(null)` in a **post-frame callback**
whenever the touch lands inside the footer's bounds.

So a control in the footer cannot leave the caret anywhere: the tap that
follows the pointer-down places it, and the frame that follows the tap takes
it away. The row that adds a line puts it back from a callback of its own,
which runs after theirs because it is registered after theirs — and it is
registered by the *screen* and not by the row, because the note gaining its
first line moves the footer one slot down a list that builds its items by
index, and the row's own element is gone by the time that frame ends.

## A checklist line is dragged by its handle

Every line that carries a box carries a grip in front of it, and the two are
one gutter: `NoteLineGutter` puts `NoteDragHandle` and then `NoteCheckbox`
into the block's `actionTrailingBuilder` slot, which is the only one drawn
without a pointer over the line. Google Keep splits the gesture the same way
— **the handle drags and the row does not**, so a press anywhere else in a
line is still a caret, a selection, or a scroll of the note. The recognizer
is an `ImmediateMultiDragGestureRecognizer` through a `RawGestureDetector`,
which is what Flutter's own `ReorderableDragStartListener` uses. **It wins
the pointer by asking for less movement than anything else in the arena**,
not by claiming it on the way down — nothing in the framework claims a
pointer on the way down. Its touch slop is zero against the scroll view's
platform one, so the first movement of any size is the handle's and a drag
that starts there cannot come out as a scroll or a selection. What that
costs is a tap that drifts a pixel: the row is lifted at once, and because
the drag has no axis until `kTouchSlop` it is drawn exactly where it already
sits and a release writes nothing — a flash of the lifted row's own shadow,
and the price of a grip that never has to win a tie.

**A line that cannot be moved shows no handle and keeps its width.** A note
this device may not write is one; so is a ticked line, whose place is the
note's own order to decide. A grip on either is a control that lies — but a
box that moved sideways when a line was ticked, or when the note went into
the trash, would shift the whole row under the reader, so the column is
reserved and left empty. What is reserved is the handle's column *and* the
gap after it: the gap belongs to the handle, so reserving one without the
other would slide every box of a read-only note 16dp left.

**The gap is outside the recognizer.** The box carries its own gap inside its
tap target, because that gap is between the box and the words and widening
the box towards them costs nothing. The handle's gap is between the handle
and the box, and a press there is a press towards the box — a drag started in
it would move a line the user meant to tick.

**A drag moves among units, and what a unit is depends on what is being
dragged.** A line heading a family — an unindented line with a run of lines
nested under it — carries that run and aims only at the gaps *between*
families: landing inside one would leave its children two levels deep, and
there is no room for that. A line heading none aims at every gap in the
unticked run, the gaps inside a family included, so every line is a unit of
one and any of them can be dropped into a family (`ChecklistOrder.unitsFor`).
"Heads a family" is read in the unticked run, so a parent whose only child is
ticked has no family left to carry. What is drawn under the finger is the head
row alone, which is what Keep carries too, and **the family folds to match
it**: the space it left, the gap the preview opens and the row in the reader's
hand are one and the same size, and the drop unfolds it
([below](#the-preview-is-a-transform-per-line-and-an-empty-slot)).
**Targets stop at the ticked lines**: they are in no unit at all, so a drop
cannot cross into them.

**What a drop writes is the note's own order and the level the place
implies.** The moved run takes fresh ranks between the units either side of
it, and the document is re-sorted to match. The level comes from where the
run landed and not from where it came: its head takes the level of the line
immediately below the whole run, so a line dropped into a family joins it,
and one dropped past the end of a family — the end of the note included —
comes out flat (`ChecklistOrder.indentAfterDrop`). That is Keep's rule in
both directions, and it is why no drop has to be aimed at a level to change
one. A run carrying children takes no level at all, because its children
would then be at two. All of it is one transaction, so one undo puts the
order and the level back together.

**A drop back into the slot the line came from writes nothing at all** —
not the order, and not the level, so a level the sideways drag put on a line
survives a drag that moves it nowhere. A nested line dropped where there is
nothing above it to belong to is outdented in the same transaction; the
repair runs after the rule and so has the last word, which is what a note
that arrived holding an orphan needs.

**The caret keeps its line, not its path.** A move renumbers every sibling it
passes, so the selection is captured as the *nodes* it is in and each end is
asked for its path again once the move is done.

**The first movement decides the axis, and it holds for the rest of the
gesture.** Down means a new place in the note and sideways means one level of
nesting, and whichever of the two the first movement past `kTouchSlop` is
longer in is what the drag becomes — so a slow diagonal grab comes out as the
gesture it leans into rather than as whichever axis was tested first. A
vertical drag keeps the column it started in and a horizontal one keeps the
row; before the first movement, the row has not moved at all. A horizontal
drag scrolls nothing, aims at nothing and moves no other line: it clamps to
one indent step, refuses to follow the finger in a direction the line cannot
go, and snaps on release to whichever side of half a step it ended on.

**A vertical drag shows nothing of the level it will land at.** The row keeps
the column it was grabbed in and the gap that opens is a slot rather than a
level; the level appears when the finger lifts. The axis lock stays literal —
a row that slid sideways while the finger ran down would be drawing a gesture
the reader is not making.

**The sideways nudge is paint, never layout** — the rule the shift the other
lines take already follows. A lifted row laid out one indent step further in
is a row the note is one indent step too narrow for, which comes out as an
overflow rather than as a nudge and re-wraps the very words being carried.

### The preview is a transform per line, and an empty slot

While a drag runs, every other unit of the note is drawn — not laid out — one
dragged row aside, in the direction that opens the gap the drop would land in,
over 180ms with `Curves.easeOut` (the notes list's own figures for the same
question, `notes-list.md`). The dragged unit's own slot stays where it is and
renders nothing — the head row is lifted out of it and the lines nested under
it keep their slots and draw nothing — and the other units pass *through* it.
Two things fall out of that: the note's total extent — and so its scroll — is
unchanged for the whole drag, and the one gap on screen is the slot the family
would land in.

**A family folds into the row that is in the air, and the fold is paint too.**
The row under the finger is the head's alone, so a family that went on
occupying three rows would have the note making room for three lines while the
user carried one — the same complaint as a gap that runs away from the finger,
in a second form. What folds it is one number, `LineReorderDrag.foldedHeight`:
the unit is aimed and shifted at its head's row, and everything *below* it is
drawn up by the rows the head gave up. The rows themselves keep their slots
and draw nothing, so the note is exactly as long as it was and the strip that
comes out at the foot of it is empty note.

Folding it in **layout** is the version that does not work, and the reason is
worth keeping: the note would be shorter by the folded rows, and a note
already scrolled to its end answers a shorter note by clamping its scroll —
which slides the content down under a finger that has not moved and takes the
target slot with it. The drag reads that clamp the way it reads any other
scroll, so the drop lands a slot away from the one the finger travelled to.
`note_line_reorder_test.dart` drags the foot of a scrolled note for that
reason alone.

`ReorderingLine` is what each line is wrapped in, and it wraps the **block
builders' output** rather than riding `AppFlowyEditor`'s `blockWrapper`: the
wrapper reaches top-level blocks only, because `PageBlockComponent` maps it
over the page's own children and a nested line is built by
`renderer.buildList` without it. A builder produces every node at every
depth.

The lifted line itself is hoisted into an `OverlayPortal`, which paints it
above every line it is dragged over. **The overlay it targets is the note's
own, not the route's**: an `Overlay.wrap` sits around the editor, because the
route's overlay covers the whole `Scaffold` and a line lifted into it slides
across the app bar and the bottom strip. A `Scaffold` paints its body before
either bar, so the note's own overlay puts the line above every other line and
under both surfaces, and clips it at the note's edges on the way. Everything
`appflowy_editor` puts up asks for the root overlay by name and is unaffected;
the hashtag card is deliberately left outside the wrap, because it is placed
in screen coordinates and belongs over the chrome rather than under it.

**What is carried is a row of the note, not the column its words are set in.**
The surface under the lifted line runs the note's full width — which is why
the wrap sits *outside* the note's 16px inset rather than inside it, and why
the picker had to be hoisted above both — while the line itself keeps the
place on that surface it had before it was picked up, and the width it was
measured at. Stretching it to the surface instead would re-wrap a long row to
a different number of visual lines the moment it was grabbed, which is not the
row the user took hold of.

The surface carries the note's own colour and a shadow that says the row is
being *held* rather than pasted over it: nearly all of the shadow below, a
hairline above, and in dark a faint lift instead, because black over a dark
note casts nothing (`AppTheme.liftedLine`, which spends what
`scrolledUnderEdge` already established for the same statement).

**A drag ends rather than hanging when what it was carrying goes.** Three
things take a drag away and none of them writes anything: the finger lifting
where the line already was, a version arriving from the account and replacing
the whole `EditorState` under it
([ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md)),
and the note unbuilding the lifted line's own slot. That last one is not
hypothetical: the note is a `ScrollablePositionedList` and builds only what is
near the viewport, while the empty slot stays at the position it started in —
so a drag held at an edge long enough auto-scrolls away from its own slot and
eventually past the point where the list still keeps it. Only one line is
carried at a time, too: a second finger on a second handle is declined,
because the geometry the first drag was measured with describes a note that
is already showing a preview.

### A `RawGestureDetector` hands its recognizers no gesture settings

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/widgets/note_drag_handle.dart
    - frontend/test/notes/note_line_reorder_test.dart
```

`RawGestureDetectorState._syncAll` constructs each recognizer from its
factory and runs the factory's initializer, and never assigns
`gestureSettings`. A recognizer built that way reads `null` and
`computeHitSlop` falls back to `kTouchSlop`, 18 logical pixels — while
`ScrollableState.setCanDrag` gives every drag recognizer it installs
`..gestureSettings = _mediaQueryGestureSettings`, which on Android is the
platform's own 8. So a recognizer competing with a scroll view is ten pixels
behind before the gesture starts, and the scroll accepts first every time.

It shows up only once the note is long enough to scroll:
`ScrollPhysics.shouldAcceptUserOffset` is false while the extent is zero, so
`setCanDrag(false)` installs no drag recognizer at all and a note that fits
leaves the handle alone in the arena. Sideways survives on the very same
handle, because a `VerticalDragGestureRecognizer` accumulates only the
vertical component and never reaches its own threshold. Vertical broken,
sideways intact, and only past a screenful of lines is the whole shape of
it.

Flutter's own `ReorderableDragStartListener` carries the missing line —
`createRecognizer()..gestureSettings` read from
`MediaQuery.maybeGestureSettingsOf(context)` — which levels the two and
leaves hit-test order to settle the tie. The handle sets a touch slop of
zero instead, so it does not depend on the tie at all. A mouse is unaffected
either way: `computeHitSlop` answers `kPrecisePointerHitSlop` for one
whatever the settings say.

A widget test cannot stumble into this. A test window carries no gesture
settings, so every recognizer in it falls back to the same 18 and the handle
wins on order — a case about the race has to give the note more lines than
its viewport **and** a `MediaQuery` whose touch slop is below Flutter's
default, and to pull in steps: a single move past every threshold at once is
resolved by whichever recognizer is offered it first, which is the innermost
one.

### `Node.key` is a `GlobalKey`, so a block cannot be built twice

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/widgets/reordering_line.dart
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

Every packaged block builder passes `node.key` as its widget's key, and that
key is a `GlobalKey` on the node itself. So the shape the notes list uses for
a dragged card — a second copy of it, painted on an `OverlayEntry` — is not
available here: two widgets carrying one `GlobalKey` is an error, and a
plain-text stand-in would lose the line's inline formatting, its box and its
strike, so it would not be the line the user grabbed.

The lifted line has to be the *same element, moved*. `OverlayPortal` does
exactly that: the overlay child stays a child of the portal in the **element**
tree — providers, `Scrollable.of` and the theme all still resolve from where
the line lives — while its **render object** is re-parented into the overlay.
The block moves between the portal's two slots in one build, and the
`GlobalKey` is what carries its element and its state across.

### A `Transform` above a line poisons every rect read through it

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/line_reorder_controller.dart
    - frontend/lib/notes/presentation/note_editor/line_reorder_drag.dart
```

`localToGlobal` walks the ancestor transforms, so the moment the preview
starts translating lines, a position measured off `node.key.currentContext`
is the position the preview put there — and feeding that back into the target
is a loop: the gap flickers between two slots under a finger that is not
moving. A **size** is not affected by a transform; a **position** is.

So the geometry is measured once, at the grab, before any transform exists,
and is re-anchored afterwards only by `scrollable.position.pixels -
startScrollOffset`, which is a number anybody can read. A line the note lays
out later — auto-scroll bringing it into view — is placed by measuring its
height and stacking that onto the neighbour whose place is already known,
never by reading its position.

### A line's block is not the row it stands in

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/line_reorder_controller.dart
    - frontend/lib/notes/presentation/note_editor/widgets/note_line_row.dart
    - frontend/lib/notes/presentation/note_editor/note_editor_style.dart
```

`node.key` sits on the block, and the 48dp row a checklist line stands in is
applied *around* it — `ConstrainedBox` and `Align` in the `blockWrapper`, not
inside the block ([above](#checkboxes-are-a-mode-over-the-note-not-a-kind-of-note),
"A boxed line stands in a row").
So a one-line item measures 24 through its own key and occupies 48 in the
note, and a drag that stacked those blocks put every unit half its true pitch
from the next.

The symptom is not a wrong answer at the drop: the gap opened where the drop
would land, every time. It is that the gap *ran away from the finger* — one
extra slot for every row dragged past, so a drag of half a note showed its
landing place near the bottom of it, and a pull of less than a whole row had
already moved the line. The drop then honoured the gap, which is what made it
read as a preview that had lost the pointer rather than as arithmetic that
was out.

`NoteLineRow` is what the wrapper marks its output with, and
`NoteLineRow.around` is what the drag measures through: the row, with
whatever the note draws above it, rather than the block inside. The block is
still what `origin` and `size` are read from — that is the thing lifted into
the air and held under the finger — and the two frames agree because the
block is centred in its row: `centres` are stacked from an anchor on the
block and so is the centre they are compared against, and the half-row
between the two anchors cancels.

A test that measured the block would have agreed with a drag that aimed with
it, which is exactly what happened: `note_line_reorder_test.dart` dragged "one
line" by a block height and passed throughout. It measures the row now, and
"the gap opens where the finger has actually got to" is the case that fails
without this.

### An `Opacity` in the note does not reach the overlay

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/widgets/reordering_line.dart
```

A ticked line is dimmed by an `Opacity` applied *around the block in the
note*, through `blockWrapper`. The lifted line's render object is not under
that `Opacity` any more — it hangs off the overlay — so a line dimmed in the
note would come back to full strength the moment it left the ground. It
carries its own dim while it is in the air, and its own background for the
same class of reason: the lines underneath it would otherwise read through it.

A ticked line no longer *has* a handle, so today only the background is
load-bearing; the dim is kept because it is one read of the node the line
already makes, and because the day a ticked line can be dragged again is not
the day anybody will remember this.

The order of those two is load-bearing, and the wrong way round is a bug that
looks like a style. The dim goes *inside* the background, never around it —
which is also where it is in the note, over the words and the box and not over
the surface they sit on. Around it, a ticked line being carried would be 65%
transparent surface and all, and the lines it is passing would show straight
through the thing in the user's hand.

### `moveNode` takes the path in the list the node is still in

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/checklist_view.dart
```

`Transaction.moveNode` is a `deleteNode` followed by an `insertNode`, and
`Transaction.add` transforms the insertion path against the deletion that is
already in the transaction — so an insertion index at or after the node's own
comes out one lower than it was written. The symptom is the classic one:
dragging a line down by exactly one slot does nothing at all.

`ChecklistView.moveLine` therefore takes its index in the space the family has
**already left** — counted among the units it is not in — and converts. That
space is also what makes the no-op rule one comparison: the index the family
started at is the drop that writes nothing, from either direction.

**A chain of moves cannot be written that way at all.** `Transaction.add`
reads every incoming path in the document *as it stood before the
transaction* and forwards it through each operation already in it, so a
position that only exists after those operations has no expression in that
space — re-sorting a whole note after a tick is not a sequence of `moveNode`
calls. What re-sorting does instead is delete each line that has to move
through the ordinary door (`deleteNode` takes the node's own path, which the
transaction forwards correctly) and then add the insertions **untransformed**,
with paths taken in the list it walks alongside them. Whatever already reads
in the target order is left alone, which is what makes that list a common
subsequence of the two orders and therefore correct.

### An overlay child is positioned in the overlay's coordinates, not the screen's

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/widgets/reordering_line.dart
```

A `Positioned` inside an `overlayChildBuilder` is measured from the overlay's
own top-left, and the route's overlay starts at the screen's — so a global
offset handed to it straight works perfectly, right up until the overlay is
scoped to something smaller. Moving the lifted line into the note's own
overlay put an app bar above it and the note's inset beside it, and the row
jumped out from under the finger holding it by exactly the distance between
the two origins.

The drag is measured globally on purpose: that is the one frame the note, the
pointer and the scroll offset all agree in. So the conversion belongs at the
last moment, where the line is placed —
`Overlay.of(context).context.findRenderObject()` is the box to convert
through. A test harness that puts the editor at the screen's origin cannot
see any of this; the one in `note_line_reorder_test.dart` gives the note a bar
above it and an inset beside it for that reason alone.
