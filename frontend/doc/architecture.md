# Client Architecture

How the Flutter client is built. **The sync model is not described here** —
it spans both sides of the wire, so it lives once in
[`doc/architecture.md`](../../doc/architecture.md) at the repo root, with the
reasoning in [`doc/adr/`](../../doc/adr/README.md). Read that first; this
covers only what is local to the client.

> **This tree is the specification of its successor.** ADR-0038 replaces it
> with a Rust core and two shells, a web page and a Flutter app for phones;
> until the Flutter shell is re-plumbed, what is described here is what the
> core has to do. Nothing here is built against the new records yet.

> See [the board](../../../keepclone-roadmap/ROADMAP.md) for what is still open
> here — the client tasks are the ones carrying `components: frontend`.

## The app

| Page | What you will find there |
|---|---|
| [How the client is cut](slices/README.md) | The eight slices, what each owns, and the five shapes every cross-slice import goes through — the registry, one directory per slice |
| [Layers and modules](architecture/layers.md) | Feature-first modules that wire themselves, the service layer that owns the transaction boundary, and how a slice is layered inside |
| [The notes list](architecture/notes-list.md) | The masonry it computes for itself: predicted card heights, the packing, the sliver adapter, and the one test the whole approach rests on |
| [The editor's two domains, and one session](architecture/editor.md) | Note versus document, what a note may carry and why it is narrower than AppFlowy's default, what `EditorSession` owns, what closing one settles, and why a live session makes sync wait |
| [What draws a note's attachments](architecture/attachment-grid.md) | The collage above the title on both surfaces: Keep's row rule, why every tile is a `SizedBox`, the states of a tile and the picture the account says is deleted, why a picture that arrives later has to evict its key, the mark while a picture is not on the server, one decode keyed on the address, and the viewer that asks before it deletes |
| [The note editor screen](architecture/editor-screen.md) | One scrolling column from header to footer, the `#` label picker, the list marker that is text on the line, the bottom bar and the markup row |
| [Typography](architecture/typography.md) | The one family the app draws with, bundled rather than fetched, and why a name in the asset manifest is what keeps a web load off Google's font host |
| [The trash](architecture/trash.md) | Why it is a screen rather than a fourth view, what its cards render, the window banner, delete forever, and the read-only editor behind a trashed note |
| [Reviewing a copy nobody asked for](architecture/conflict-review.md) | What says a note is a copy, why the marking is derived from two notes rather than stored, the three outcomes, and the case with nothing to compare |

## Storage

| Page | What you will find there |
|---|---|
| [Persistence (Drift / SQLite)](architecture/persistence.md) | Every table and who owns it: the domain tables, sync's bookkeeping, why the two holds are not one hold, and where the database and the attachment bytes sit on a device and in a browser |
| [Labels](architecture/labels.md) | Labels by id, the case-and-accent fold that orders and compares names, and why every comparison goes through `LabelIndex` |
| [The outbox](architecture/outbox.md) | What this device owes itself a snapshot of versus what it owes the server, coalescing, and the app-exit hooks |

## Sync

| Page | What you will find there |
|---|---|
| [The sync engine](architecture/sync-engine.md) | What one flush does: the pause a full account puts on the push and the moments storage is read, the quarantine replay, the payload format rungs, and what a degraded rung costs on the way out |
| [The outbox gate](architecture/outbox-gate.md) | The five reasons a queued row is held and why a full account is not one, how a fork is resolved per record, and the conflict copy that follows |
| [Rejoining an account](architecture/rejoining-an-account.md) | The dropped cursor, the mark enrolment leaves, and the pass that works out what the account deleted |
| [When sync runs, and what happens when it fails](architecture/sync-scheduler.md) | The scheduler and its two passes, the module's per-session stack, the activation value, failure classification, and the API floor |
| [The record gateway](architecture/record-gateway.md) | The sealed envelope at the transport boundary, one handler per slice in both directions, addressing, and deletion routing |
| [Settings, device preferences, and bootstrap](architecture/settings-and-bootstrap.md) | Where applying a record is not an overwrite, what the settings row carries, what stays on the device, and the fetch before the first pull |
| [Attachments on the client](architecture/attachments.md) | The three seams a blob goes through and the pass that drives them, the framing, why every attach is a blob of its own, the two orderings, the full copy — every picture a note names on the device, and nothing else — the pass beside the flush in the order it runs, notes first, and what a failure does, a 404 as "not yet" and the one wanted set, what is kept once it hashes, a full account and a picture too large for the server, the free that lets go of what no note names and the lock that keeps a store out of its way, the launch drop and the two meanings of "named", how a copy gets pictures of its own, where a picked picture comes in, and deleting as an act — which writes delete, the queue the flush sends first, and why a drawn list is not the note's |
| [What sync says about itself](architecture/sync-status.md) | One `SyncStatus` behind every surface: the two axes, how loud each cell is, the activity floor, a full account as a state, and the screens that read it |

## Account

| Page | What you will find there |
|---|---|
| [Auth](architecture/auth.md) | The sign-in gate, the never-expiring token, and the single choke point that reacts to a refused one |
| [Keys](architecture/keys.md) | Which file holds which primitive, where a human secret is used, and the passphrase rewrap |

## Working on the client

| Page | What you will find there |
|---|---|
| [What's not here (yet)](architecture/scope-and-limits.md) | The client-side gaps, and what is declined rather than missing |
| [Testing](architecture/testing.md) | Why widget tests here are sociable, the two rules that follow, and what the golden-path check drives |

**The traps are on the pages their subjects are on.** Drift's stream and
zone behaviour is in [`persistence.md`](architecture/persistence.md), the
fake clock's in [`testing.md`](architecture/testing.md), AppFlowy's and the
`Scaffold`'s in [`editor-screen.md`](architecture/editor-screen.md) — each
under a heading that states the claim, carrying the paths it is about.
`cairn context <path>` is what finds them, and
[`doc/architecture/traps/schema.yml`](../../doc/architecture/traps/schema.yml)
is the format.
