# Product Notes


## What this is

A self-hosted, open-source Google Keep alternative. The original
motivation: full control, no vendor lock-in, sync across web and
Android without giving up ownership of your notes.

## Status: architecture prototype

The current codebase is deliberately scoped to proving the *architecture*
out — offline-first storage, a clean editor/sync boundary — rather than
shipping every feature below. See [architecture.md](architecture.md) for
how it's built.

## Feature checklist

### Working today
- [x] Basic note: title + rich text — bold, italic, underline and two
      heading levels, and nothing else. What a note may carry is what the
      toolbar can make, plus a bulleted or numbered marker that is text on
      the line the way Keep's is; typing markdown leaves the characters as
      typed
      ([ADR-0006](adr/0006-appflowy-editor-stays.md))
- [x] Pin notes
- [x] Archive notes
- [x] Labels: an inline picker in the editor, and a screen to manage them
- [x] Note colour: Keep's eleven plus Default, stored as one hex on the
      record and rendered per brightness
      ([ADR-0033](adr/0033-note-colour-is-a-hex-rendered-per-brightness.md))
- [x] Trash: a deleted note waits out a retention window — 7 days like
      Keep, or 14 or 30 — before it is purged everywhere
- [x] Offline-first: works fully with no server, survives app restart
- [x] Local undo/redo, scoped to the current editing session
- [x] Sync in both directions: queued changes push, and remote changes
      pull and are applied to local state, a note open in the editor
      included — the core's engine, driven by the shell's timer
      ([`core/doc/architecture/sync.md`](../core/doc/architecture/sync.md))
- [x] Concurrent edits merge rather than overwrite — every record is a
      CRDT document
      ([ADR-0040](adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)),
      and a device back past the horizon keeps its side as a copy
      ([ADR-0027](adr/0027-fork-detection-and-resolution.md))
- [x] End-to-end encryption, on for every account, with no switch and no
      per-note choice — see [`encryption.md`](encryption.md)
- [x] A passphrase, and a recovery kit any signed-in device can show again
      — it is what opens the account on a new one; see
      [`recovery.md`](recovery.md)
- [x] Sync status in the app: when it last synced, what failed, and which
      records need attention
- [x] Real backend: self-hosted sync server (`backend/`), API-key auth with
      per-device tokens, per-account isolation, `docker compose up`
- [x] Authentication (enrol once per device with an API key; token in the OS
      keychain), plus a devices screen that names and revokes them
- [x] Sort the list by last edited, date created or title, either way round;
      pinned notes still come first
- [x] Put the notes in your own order: hold a card, move it, drop it. It is
      the order the app starts on, and it is offered on the main list alone
      ([ADR-0015](adr/0015-ordering-via-rank-strings.md))
- [x] Settings: theme (light, dark or system), how long the trash keeps a
      note, and how much quiet passes before an edit is sealed
- [x] Checkboxes — one document with a rendering mode on top, so every line
      gains a checkbox when the toggle is on
      ([ADR-0007](adr/0007-checklists-are-a-view.md)). Showing them, ticking
      a line, unticking everything, deleting what is ticked and hiding them
      again; a ticked item sinks into a collapsible checked section below the
      unticked ones and comes back to where it was; an item nests one level
      under another by dragging its handle sideways, and a family moves as
      one when it is dragged up or down. Hiding the boxes drops the ticks and
      the nesting for good, the way Keep does, and leaves every line where
      the sinking put it
- [x] Android, from `mobile/`, verified on a device. It needs Android 7.0
      (API 24) or later, and Android 6 is out. The Flutter tool sets that
      floor, not a preference: it rewrites a lower `minSdk` in the app's
      Gradle file on every build. The floor is `flutter.minSdkVersion` in
      `mobile/android/app/build.gradle.kts`, which follows the Flutter
      that `mobile/.fvmrc` pins, so a Flutter upgrade can raise it
      ([how](../mobile/doc/architecture/android-build.md#the-flutter-tool-rewrites-a-minsdk-below-24-in-this-file))

### Planned, not built yet
- [ ] Live delivery (WebSocket/SSE + push wake-up); clients poll every 5s
- [ ] FTS search — the screen opens, and nothing searches yet. It has to be
      client-side, because the server never sees plaintext.
- [ ] Background images
- [ ] Version history: older versions are kept, at a cadence you choose in
      settings, and nothing shows them yet
- [ ] Sharing and key rotation — specified in
      [`encryption.md`](encryption.md), deliberately unbuilt
- [ ] Web: a DOM shell over the same core, in a browser worker, and the
      desktop as that page installed
      ([ADR-0038](adr/0038-one-rust-core-and-a-shell-per-platform.md));
      `F099`
- [ ] iOS (nice-to-have, not a priority)

The whole backlog, ordered, is on the roadmap, a directory beside
this repository: `roady roadmap store` prints where it is.

### Explicitly out of scope
Voice memos, drawings/canvas, reminders, collaborative editing. Scale isn't
a goal — this is built for one person's notes, synced across their own
devices.

Two things v1 put here have since moved onto the roadmap rather than out of
it: **sharing**, which the encryption design already specifies, and
**importing from Google Keep**, which is a release of its own.

## Backend (built)

Lives in [`backend/`](../backend/README.md): self-hosted Spring Boot +
Kotlin + Postgres, API-key auth, `docker compose up`. Intended to
run inside a private WireGuard network rather than exposed publicly. It
answers what the core's sync engine asks of it — `push` and `pull`, plus
fetching named records and the two purges — through the engine's `Http`
port (`core/crates/keepclone-sync`).

The defining decision, explained in
[`architecture.md`](architecture.md): the
server never reads note content. It stores, orders, and distributes opaque
blobs. That is what made end-to-end encryption a client-side addition
rather than a rewrite when it shipped, and it is what a hosted offering
would rest on.

## Business model (musings from v1, one of them now settled)

- Self-hosted: consider a lightweight one-time supporter badge (à la
  Immich); open to revisiting.
- Hosted: e2e encryption is no longer the open question it was — it ships
  on for every account, and the server already holds nothing it could read.
  What remains is real authN/authZ and the ops burden of running a service
  for other people. Not currently planned.
