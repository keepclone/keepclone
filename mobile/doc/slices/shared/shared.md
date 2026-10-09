# `shared` — what every screen asks and says alike

The pieces several slices show in the same words and the same look,
written once so a change to one reaches every screen that shows it.

```text
lib/shared/
  confirm_step.dart    confirmStep: one yes-or-no question, a title, a
                       sentence and the action's name; Cancel and the
                       action as two text buttons; dismissing it is no;
                       the content scrolls at a large font
  trouble_panel.dart   TroublePanel: what a screen shows in place of its
                       content when its read failed — the sentence and a
                       filled Try again
  shared_words.dart    the sentences more than one slice says: a core
                       that did not answer, in full and as the fragment
                       the editor's "…, so …" sentences build on, a
                       device no longer signed in, and a delete forever
                       refused over a change this device cannot read yet
  not_built_yet.dart   sayItIsNotBuiltYet: the dialog a control that
                       belongs to a later unit answers with, titled with
                       what was tapped; the drawer's tiles and the
                       editor's controls show it
  relative_time.dart   "3 hours ago": the one way the app says how long
                       ago, and "Sep 12" past a week, of a DateTime;
                       sync's words, the more sheet and the devices
                       screen say time through it
```

## What it owns, and what it deliberately does not

It owns **how** a question is asked, how a failed read is shown and how
a shared sentence is spelled. It owns no **when** and no **which**: the
screen decides whether to ask, what the question says and what follows
a yes, and which sentence a refusal gets. So nothing here knows the
core — no `CoreClient`, no `Failure` — and a question's words stay with
the slice that asks it, beside the doc that says why it is asked. The
time words take a `DateTime` for the same reason: which unit a core
field is in is `core`'s to decide (`lib/core/core_times.dart`), and the
words never learn it.

## Why it is a slice of its own

The list, the editor, the labels, the pictures, sync and auth all ask
the same question, show the same panel or say the same sentence. `auth`
reaches only `core`, and `core` is the seam in front of the Rust core,
no home for a widget. Inside any feature slice, the others could reach
it only through edges that do not exist or would close a cycle — the
editor cannot reach the list, nor labels the editor. Here every slice
reaches it and it reaches nothing, as `colour` is for a note's colour.

## The edges

None. `auth`, `editor`, `labels`, `list`, `pictures` and `sync` reach
it through `mobile/lib/shared/**`.
