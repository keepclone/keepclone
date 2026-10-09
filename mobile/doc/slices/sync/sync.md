# `sync` — whether the notes are getting through

Everything the app says about sync, and the half of `ADR-0032`'s
schedule that belongs to a shell: the core answers *when* it wants to be
asked again, and this asks.
[`mobile/doc/architecture/sync.md`](../../architecture/sync.md) is how
it is built — the clock, the lifecycle mapping, what the core answers
and what it does not, and the four traps under it.

```text
lib/sync/
  sync_running.dart          the port `app` reaches: the timer, the
                             lifecycle observer, and the one presence
                             published down the tree
  sync_clock.dart            one timer over Schedule's four instants —
                             the trash's emptying among them — and the
                             AppLifecycleState mapping
  sync_presence.dart         the Status and the unacknowledged notices,
                             read on mount and refreshed on the stream;
                             core's StatusPresence is the part of it a
                             pushed editor reads
  sync_words.dart            the status sentences, the picture lines,
                             the set-aside reasons and the too-large
                             sentence, and isMoving, the one rule for
                             the pulse and the busy button; pure
                             functions, no widgets. How long ago is the
                             editor's relativeTime, one wording for both
  copy_words.dart            the notice's and the review's wording
  sync_screen.dart           the page the indicator opens
  copy_review_screen.dart    the copy beside the note, the copy alone,
                             or the notice when the copy has gone
  widgets/                   the two ports `list` reaches, the run
                             it hands them, and the banners and
                             cards behind them
```

## What it owns, and what it deliberately does not

It owns **the timer, the lifecycle feed and the drawing**. What sync is
doing, whether it can, how loud to be, what would help, when the next
pass is due and which copies were kept are the core's, already derived
(`core/doc/architecture/application-api.md`, `ADR-0032`). A shell handed
those inputs would run the ladder itself, and two surfaces deriving it
independently is the defect `ADR-0032` exists to prevent.

Three rules follow, and each is a gate line on this slice:

- **Nothing repeats on a period.** The schedule is four absolute
  instants; one timer is armed at the earliest and re-armed after every
  action, and the sync screen's countdown re-arms a one-shot each
  second. `Timer.periodic` appears nowhere under `lib/sync/`.
- **The five axes are switched on inside this slice and nowhere else.**
  `Health`, `Loudness`, `Severity`, `Remedy` and `Activity` are the
  core's answers, and a second surface reading them is a second place
  they can be read differently.
- **Nothing the core answered is rendered.** A `Failure` becomes a
  sentence written in `sync_words.dart`.

What is not here: the storage figure `ADR-0035` would draw a bar from —
no reply carries the account's bytes — and any comparison the core
computes between a copy and its note. The review screen reads the two
notes itself, because there is no reply that holds both.

## Its edges, and the slices that reach it

`shared`, through `shared_words.dart`, for the core-gone and signed-out
sentences every screen says alike. `core`, through `mobile/lib/core/**`, for every answer it draws; and
`editor`, through `note_editor_screen.dart`, for the one route out of
the sync screen into a note: a note holding a picture the server
refused as too large is put right in its editor, so its card's
*Open note* pushes that screen, as the list does. And through
`relative_time.dart`, so "Last synced …" and the more sheet's
"Edited …" say time in one wording.

`app` reaches this slice through `sync_running.dart`, which wraps the
whole open phase; `list` reaches it through the two widgets it hosts,
`widgets/sync_status_action.dart` in the app bar and
`widgets/sync_banners.dart` as the first sliver of its scroll view,
and through `widgets/run_covered.dart`, the type of the run each is
handed. Both read the presence from the tree, so the list's own
constructor carries nothing of sync; what they take from the list is
how it runs a route over itself, and every push they make — the sync
screen, the copy review — goes through it, so the list is paused
beneath. The sync screen is handed that run too, and pushes the copy
review through it from the copy banner it draws at its top. Nothing
here names the list. `editor` and `pictures` reach
nothing here: the presence a pushed editor is handed is typed as
`core`'s `StatusPresence`, which `SyncPresence` implements, so the edge
between `sync` and `editor` runs one way, from here.
