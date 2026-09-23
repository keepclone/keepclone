# `labels` — the account's labels, kept in order

The screen the Edit on the drawer's labels heading and `Create new
label` push: the account's labels made, renamed, moved to the label
trash, brought back and deleted for good, every one of them through
the core.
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
```

## What it owns, and what it deliberately does not

It owns **which row is open and which question is on screen**. What
the labels are, their names, their order, whether a name may be used,
which trashed label a create brings back and what a purge does to the
notes carrying a label are the core's
(`core/doc/architecture/application-api.md`, "Labels, and the names
that must not be lost").

What is not here: ticking labels onto notes, which is the list's label
sheet over a selection; the drawer's label rows, which are the list's.

## The one edge it has

`core`, through `mobile/lib/core/**`. The list reaches this slice
through `labels_screen.dart` and nothing under it; nothing here reaches
the list back.
