# The labels screen, and the label sheet

The account's labels, made, renamed, moved to the label trash, brought
back and deleted for good — each through one core command, and the
list read again after it. Reached from the Edit on the drawer's labels
heading (at rest) and `Create new label` (the create row focused),
the old client's two entry points and Keep's. The slice is
[`slices/labels/labels.md`](../slices/labels/labels.md).

The same slice holds the label sheet: labels put on or taken off a set
of notes, and one created on them on the spot. It is the last section
here.

```text
SD  a rename, and a rename the core refuses

 LabelsScreen                         core
  ── RenameLabel(id, typed) ────────▶
  ◀─ Done ───────────────────────────
  ── Labels ────────────────────────▶
  ◀─ [Label{id, name, trashed, …}] ─   drawn as answered; the row closes

  ── RenameLabel(id, typed) ────────▶
  ◀─ Refused(LabelNameInUse) ────────   one sentence; the row stays open
                                        with what was typed; nothing else
                                        is sent
```

## What the screen decides, and what it does not

```yaml
the screen decides:
  - which row is open for a new name, and whether the create row is
    in its typing state
  - which question is on screen, and that cancelling it sends nothing
  - which sentence answers a refusal
the core decides:
  what the labels are, and in what order:   Labels
  whether a name may be used:               CreateLabel / RenameLabel,
                                            refusing LabelNameEmpty or
                                            LabelNameInUse
  which trashed label a create brings back: LabelCreated, under the
                                            trashed label's own id
  what happens to the notes carrying it:    TrashLabel (nothing) /
                                            PurgeLabel (stripped, with
                                            its history cut)
```

**No name is folded, trimmed, compared or ordered here.** A name is
sent as typed. The fold that decides whether two names collide exists
once, in the core (`core/doc/architecture/application-api.md`, "Labels,
and the names that must not be lost"); a second one here would let a
name be refused by one rule and stored by the other. The list is split
into labels in use and labels in the trash on the answer's own
`trashed` field, and each part keeps the order `Labels` gave it.

**The one comparison is about the edit, not the name.** A rename row
that is done with its field holding exactly what it opened with sends
nothing: the person changed nothing. Nothing is trimmed first, so a
name with a space added is a rename, and the core answers it.

**A create that matches a trashed label is not detected.** The core
answers it by bringing that label back under its old id, and the next
`Labels` read draws it among the labels in use.

## Every write re-reads `Labels`

A list patched here would be a second answer to a question the core
already answers. So each command that the core took is followed by a
`Labels` read, and the screen draws only what that answered. It does
not listen for `LabelsChanged`: after its own write the read already
answers what the event would say, and a change another device made
while it is open is drawn at its next read. A refusal sends nothing
further — except `NoSuchLabel`, which says the label is gone, and
`LabelNotInTrash`, which says a label under Deleted labels was restored
meanwhile: either way the row closes and the list is read again, so the
row does not linger where the account no longer has it.

**One tap, one send.** While a question or a write is out, no other
starts and the label trash's buttons are off, as on the account screen:
a second tap on a button whose command is in flight would send it
twice.

## What the create row does, as the old client's did

```yaml
an empty field, submitted:   the row closes; nothing is sent, nothing
                             is said
a name the core takes:       the field clears and the row closes, idle
a name in use:               '"<typed>" already exists'; the row stays
                             open with what was typed
```

The old client trimmed before it checked for empty; this screen checks
only for an empty field, and sends a name of spaces as typed so the
core's blank rule answers it (`A label needs a name.`). The name in the
in-use sentence is the person's own text, not anything the `Failure`
carried.

## The four refusals, and the rest

```yaml
LabelNameEmpty:  "A label needs a name."
LabelNameInUse:  '"<what was typed>" already exists'
NoSuchLabel:     "That label is no longer there."
LabelNotInTrash: "Restored on another device — not deleted."
SignedOut:       "This device is no longer signed in to the account."
anything else:   "Your labels could not be changed. Try again."
no answer:       "The app could not reach its own core. Try again."
```

Each is written here. Nothing a `Failure` carries — not even the name
`LabelNameInUse` holds — is rendered; `no_secret_is_rendered_test.dart`
walks the screen answered and refused. `LabelNameInUse` also carries the
id of the label holding the name; it is never rendered either, and only
the editor's `#` picker acts on it (`editor.md`).

## Deleting a label, and deleting it for good

Both ask first, and say what the core does. `Delete` moves the label
to the label trash: the notes keep it, hidden, until it is deleted from
there, which is why it can come back. `Delete forever` is `PurgeLabel`,
which takes the label off every note that carried it and out of their
history (ADR-0018). The dialog says so because the core does it; no
Dart strips a label from a note.

**Only a label still in the label trash is deleted for good.** The
dialog is asked from a row under Deleted labels, and another device
may restore that label while it is open; once that restore is pulled,
the core refuses the purge with `LabelNotInTrash` and writes nothing.
The screen says so in the words the notes trash uses for the same race
(`notes-list.md`) and reads `Labels` again, which draws the label
among the ones in use. A restore not pulled yet is not seen, and the
purge goes through (ADR-0013).

A label the notes list is showing that is trashed or purged here
sends the list back to `Notes` when this screen is left: the list
reads `Labels` on return and finds the label gone by its id. Only that
answer counts, so a label deleted and restored before leaving keeps
its view. Another device deleting it does the same the moment the
pass that pulled it raises `LabelsChanged`, or on return when a route
covers the list (`notes-list.md`, "One screen, several
destinations"). A label merged into another does not go home: `Labels`
names the merged id among its survivor's `aliases`, and the list
follows its view to the survivor, under the survivor's name.

## The label sheet over a set of notes

The batch bar's `Label` opens it over the selected notes, as Keep's
selection does and the old client's `LabelsScreen.select` did. The
editor opens it over the one note it holds, from a label chip or the
more sheet's `Labels`, as Keep does from an open note and the old
client's `openLabelSelection` did from the same two places. It is a
modal bottom sheet over its host, applying live, and it takes only
ids, so one note's id opens it unchanged: titled `Label note`, and
with every mark `All` or `None`, because that is all
`LabelsCarried` answers over one note.

```text
SD  a tap on a dashed row, over three notes

 list          openLabelSheet / sheet            core
  ── ids ─────▶
               ── LabelsCarried(ids) ───────────▶
               ◀─ [{id, name, coverage}] ────────   drawn as answered
                  tap "Home" (Some): rows off
               ── (list pauses its view)
               ── AddLabel(a, home) ────────────▶  one per id the
               ── AddLabel(b, home) ────────────▶  sheet opened over,
               ── AddLabel(c, home) ────────────▶  each answered
               ── (list resumes: one redraw)
               ── LabelsCarried(ids) ───────────▶
               ◀─ [..., Home: All, ...] ─────────   marks := the answer;
                                                    rows on
```

```yaml
the sheet decides:
  - which rows the field lets through, and whether a create row shows
  - that a write is out, so no row and no create takes another
  - which sentence answers a refusal, said inside the sheet
the core decides:
  which labels there are, in what order:  LabelsCarried
  how much of the notes carries each:     LabelsCarried, counted in
                                          notes, merged ids folded in
  whether a name may be used:             CreateLabel
  which trashed label a create restores:  CreateLabel
  what a removal takes off:               RemoveLabel, every id
                                          resolving to the label
the list supplies:
  the ids, and a run that pauses its view around the writes
the editor supplies:
  its one note's id, the screen's own client — never the session's,
  so each write re-reads the note and the chips follow it — and a run
  that sends each write once, pausing nothing
```

**The marks are read, never predicted.** `openLabelSheet` reads
`LabelsCarried` before anything is drawn, so a label made on another
device since is listed and a failed read opens nothing. After every
tap and every create the sheet reads it again and draws that answer
alone: a tap refused for every note leaves the mark where the core
has it, and one refused for some notes shows the core's `Some`. The
cost is one document read per named note each time, what opening a
view costs. A re-read that fails keeps the last marks and says so.

**It acts on the ids it was opened over.** A note that refused one tap
is asked again on the next. The sheet never narrows the list's
selection to the refused notes, nor clears it on closing. What it does
not stop is the list's own rule that a note leaving the view leaves the
selection: taking a label off in that label's view takes the notes out
of the view, and the selection empties with them while the sheet is
still open. The sheet keeps its ids and acts on them regardless.

**The field filters what is drawn, and nothing else.** `Enter label
name`, not focused on opening: a row shows when the core's
`LabelsMatching` names its id for what was typed — its name contains
the text with case, accents and `ß` ignored by `name_order`'s fold, so
`zurich` draws "Zürich", as the old client's filter and the editor's
`#` picker do. The rows drawn are `LabelsCarried`'s, joined by id, so
each keeps its mark and its place. An empty field draws every row and
asks nothing; while a match is out the rows last drawn stay, an answer
for text no longer in the field is dropped, and a match that fails
keeps the rows and says `The labels could not be read. Try again.`,
which the next match that answers takes back.

It never decides whether two names are one label; the fold that does
is the document crate's (`core/doc/architecture/application-api.md`,
"Labels, and the names that must not be lost"), and keeps accents: a
search finding "Zürich" for `zurich` does not make `zurich` its name.

**Create is offered for anything typed**, as `Create "<typed>"`,
whatever rows are listed, and sends the name as typed. The id
`CreateLabel` answers is put on every note and the marks are read
again; the field clears. An empty field offers nothing and its submit
sends nothing.

```yaml
a tap refused for some or all notes:
                  '<n> note(s) could not be labelled. Try again.'
                  ('unlabelled' for a removal)
SignedOut:        "This device is no longer signed in to the account."
AccountFull:      "This account is full. Empty the trash, or remove
                   some pictures."
LabelNameInUse:   '"<what was typed>" already exists'; the field keeps
                  it, and nothing else is sent
LabelNameEmpty:   "A label needs a name."
another create refusal:  "Your labels could not be changed. Try again."
a read that fails:       "The labels could not be read. Try again."
no answer:        "The app could not reach its own core. Try again."
```

As on the labels screen, nothing a `Failure` carries is rendered;
`no_secret_is_rendered_test.dart` walks the sheet answered and
refused.
