# `labels` — the account's labels, kept in order, and put on notes

The screen the Edit on the drawer's labels heading and `Create new
label` push: the account's labels made, renamed, moved to the label
trash, brought back and deleted for good, every one of them through
the core. And the label sheet: labels put on or taken off a set of
notes — a selection, or the one note open in the editor — or created
on them, with every mark the core's answer.
[`mobile/doc/architecture/labels.md`](../../architecture/labels.md) is
what the screen may decide and what it may not.

```text
lib/notes/labels/
  labels_screen.dart            the screen, its two entry points, the
                                one open row, the write-then-re-read,
                                and the sentence for each refusal
  widgets/label_rows.dart       the create row, a label at rest, a
                                label open for a new name, and a label
                                in the label trash
  widgets/confirm_label_delete.dart   the two questions: trash, and
                                delete forever
  open_label_sheet.dart         the read, then the sheet: the one way
                                it is opened, from a selection or a
                                note
  label_sheet_actions.dart      what the sheet sends over its ids —
                                the read, a tap, a create — and the
                                sentence for each refusal; the run
                                type a host supplies
  widgets/label_sheet.dart      the sheet: the title, the filter field,
                                the create row, the rows as the last
                                read answered them, the notice line
```

## What it owns, and what it deliberately does not

It owns **which row is open and which question is on screen**, and
on the sheet which rows the field lets through and whether a write is
out. What the labels are, their names, their order, how much of a set
of notes carries each, whether a name may be used, which trashed label
a create brings back and what a purge does to the notes carrying a
label are the core's (`core/doc/architecture/application-api.md`,
"Labels, and the names that must not be lost").

What is not here: the drawer's label rows, and the selection the sheet
is opened over, which are the list's; the chips and the more sheet it
is opened from over one note, which are the editor's; how a host runs
the sheet's writes, which the host supplies.

## Its edges

`core`, through `mobile/lib/core/**`, and `shared`, through the one
question, the panel for a read that failed and the shared sentences.
The list reaches this slice
through two ports, `labels_screen.dart` and `open_label_sheet.dart`,
and the editor through the second and `label_words.dart`; nothing under them is
reached, and nothing here reaches the list or the editor back.
