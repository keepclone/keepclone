# The labels screen

The account's labels, made, renamed, moved to the label trash, brought
back and deleted for good — each through one core command, and the
list read again after it. Reached from the Edit on the drawer's labels
heading (at rest) and `Create new label` (the create row focused),
the old client's two entry points and Keep's. The slice is
[`slices/labels/labels.md`](../slices/labels/labels.md).

```text
SD  a rename, and a rename the core refuses

 LabelsScreen                         core
  ── RenameLabel(id, typed) ────────▶
  ◀─ Done ───────────────────────────
  ── Labels ────────────────────────▶
  ◀─ [Label{id, name, trashed}] ─────   drawn as answered; the row closes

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

There is no event saying the labels changed, and a list patched here
would be a second answer to a question the core already answers. So
each command that the core took is followed by a `Labels` read, and
the screen draws only what that answered. A refusal sends nothing
further — except `NoSuchLabel`, which says the label is gone: its row
closes and the list is read again, so the gone row does not linger.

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

## The three refusals, and the rest

```yaml
LabelNameEmpty:  "A label needs a name."
LabelNameInUse:  '"<what was typed>" already exists'
NoSuchLabel:     "That label is no longer there."
SignedOut:       "This device is no longer signed in to the account."
anything else:   "Your labels could not be changed. Try again."
no answer:       "The app could not reach its own core. Try again."
```

Each is written here. Nothing a `Failure` carries — not even the name
`LabelNameInUse` holds — is rendered; `no_secret_is_rendered_test.dart`
walks the screen answered and refused.

## Deleting a label, and deleting it for good

Both ask first, and say what the core does. `Delete` moves the label
to the label trash: the notes keep it, hidden, until it is deleted from
there, which is why it can come back. `Delete forever` is `PurgeLabel`,
which takes the label off every note that carried it and out of their
history (ADR-0018). The dialog says so because the core does it; no
Dart strips a label from a note.

A label the notes list is showing that is trashed or purged here
sends the list back to `Notes` when this screen is left: the list
reads `Labels` on return and finds the label gone by its id. Only that
answer counts, so a label deleted and restored before leaving keeps
its view. Another device deleting it does the same at the list's next
read, when the drawer opens (`notes-list.md`, "One screen, several
destinations"). A label merged into another goes home too, as a known
limit: `Labels` omits merged ids, so the list cannot tell a merge from
a purge.
