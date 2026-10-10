# How the shell is cut

Each slice is a directory here holding a `meta.yml` a program reads and a
page a person reads; the format is
[`doc/architecture/slices/schema.yml`](../../../doc/architecture/slices/schema.yml)
at the repository root, and `cairn arch check` says whether this registry
is still true.

| Slice | Owns | What it is |
|---|---|---|
| [`app`](app/app.md) | `lib/*.dart`, `test/*.dart` | the composition root, and what it routes on |
| [`auth`](auth/auth.md) | `lib/auth/`, `test/auth/` | getting onto an account and staying on it: enrolment, opening, the account's own screens |
| [`colour`](colour/colour.md) | `lib/notes/colour/`, `test/notes/colour/` | a note's colour: the eleven swatches, what each paints in either brightness, the control's rung over one, and the sheet a colour is picked from |
| [`core`](core/core.md) | `lib/core/`, `test/core/`, `test/support/`, `tool/measure/` | the seam in front of the Rust core, and the checks over it |
| [`editor`](editor/editor.md) | `lib/notes/editor/`, `test/notes/editor/` | writing one note: a text field over the core's session, and the mapping under it |
| [`labels`](labels/labels.md) | `lib/notes/labels/`, `test/notes/labels/` | the account's labels: made, renamed, trashed, restored and purged through the core |
| [`list`](list/list.md) | `lib/notes/list/`, `test/notes/list/` | the notes a person opens the app to: windows of a core view, the masonry over them, and the screen that holds both |
| [`log`](log/log.md) | `lib/log/`, `test/log/` | the log on this phone: the file every record is kept in, the level the person chose, the screen that reads and clears it, and the share sheet it leaves through |
| [`pictures`](pictures/pictures.md) | `lib/notes/pictures/`, `test/notes/pictures/` | a note's pictures: the picker and its measurement, the collage's packing shared by the card and the editor, the tile and its mark, the viewer |
| [`shared`](shared/shared.md) | `lib/shared/`, `test/shared/` | what every screen asks and says alike: the one yes-or-no question, the panel for a read that failed, and the sentences more than one slice says |
| [`settings`](settings/settings.md) | `lib/settings/`, `test/settings/` | what the account and this device let a person change: the screen, the theme mode the shell keeps, and the standing nudge to save the recovery kit |
| [`sync`](sync/sync.md) | `lib/sync/`, `test/sync/` | whether the notes are getting through: the timer over the core's schedule, the lifecycle feed, the indicator and its screen, the banners, and the copy a horizon kept |

**One boundary earns its keep above all the others**: everything that
talks to the core goes through
`lib/core/`, and the app composes what is above it. The cut this app
grows into is the client's — feature-first, `notes/`, `auth/`, `sync/`,
each with `data/ domain/ presentation/` — and a slice per feature lands
with the feature, naming `core` and the port it reaches it through.

## What the check can see, and what a grep has to

`core`'s rule has two halves. The half `cairn arch check` enforces is
that a feature slice reaches the core only through `lib/core/**`. The
other half — that exactly one file names `package:keepclone_core`, and
exactly one names the two secret crossings — is a gate line in
[`doc/toolbox.md`](../../../doc/toolbox.md), for the reason the next
section gives.

## Why the Dart binding package is not here

`packages/keepclone_core/` sits under this tree because `fvm` runs only
where the Flutter pin is, and it belongs to the **core's** registry all
the same: it is the generated Dart half of
`core/bindings/flutter/src/api.rs`, two halves of one seam
([`core/doc/slices/bindings-flutter/`](../../../core/doc/slices/bindings-flutter/bindings-flutter.md)).
This registry claims `mobile/lib`, `mobile/test` and
`mobile/tool/measure`, and the package is none of them.

A `package:keepclone_core/...` import from `lib/` therefore crosses no
boundary this registry can see: the check builds each registry's
`package:` prefixes from that registry's own source roots, and a prefix
it does not own resolves to nothing.
