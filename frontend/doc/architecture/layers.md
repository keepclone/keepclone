# Layers and modules

## What this is

An offline-first notes app (a Google Keep-style clone), built as an
**architecture prototype**: the goal was a clean, extensible foundation for
multi-device sync and conflict resolution later, not a feature-complete
app yet. See [`doc/prototype.md`](../../../doc/prototype.md) for the product
roadmap and what's still missing.

## Layers

**Which slices there are and what each owns is
[the registry](../slices/README.md)** — one directory per slice, with the
ports every cross-slice import goes through, and `cairn arch check`
keeps it true. This page is what happens *inside* one.

**Feature-first, matching the backend's package-by-feature layout.** Within a
module, dependencies point inward: `presentation -> domain -> data`, and
nothing in `data/` or `domain/` imports Flutter widgets.

**Each feature is a module that wires itself**
([ADR-0022](../../../doc/adr/0022-features-are-modules.md)). One class per
feature builds its own parts, takes what it needs from other modules as
constructor arguments, publishes its API as a list of `providers`, and
disposes what it built. `app.dart` constructs the modules in dependency
order, flattens their providers into one `MultiProvider`, and disposes
them — it wires, it does not implement.

`core/module.dart` holds the interface. There are four modules, constructed
in dependency order in `app.dart`: `settings/settings_module.dart` first,
because the other three read the account's pointers through it; then
`notes/notes_module.dart`; then `auth/auth_module.dart`, which owns the
session's authenticated clients and the single reaction to a refused token;
then `sync/sync_module.dart`, which moved the flush timer out of `app.dart`
and takes its client factory from auth.

**A table definition lives with the domain that owns it**, not in a schema
folder: `notes/data/notes_table.dart`, `sync/data/record_snapshots_table.dart`.
You navigate by feature, so the schema for a feature should be where you are
already looking — `Documents` sitting three folders from `Note` was a real
obstacle, not a hypothetical one.

`database/app_database.dart` is the exception and is a composition root, like
`main.dart`: it imports every table because the schema genuinely is one
artifact, with one `schemaVersion` and one ordered `MigrationStrategy`. Note
that Drift routes all runtime access through the generated `AppDatabase`
(`_db.notes`, `NotesCompanion`), so repositories import *it* rather than the
table files -- moving a table changes where you read the schema, not who
depends on it.

## The service layer

A feature is `presentation → service → data`
([ADR-0022](../../../doc/adr/0022-features-are-modules.md)'s 2026-08-10
revision). **The service holds the business rules and owns the transaction
boundary; the repository holds rows and queries and does not leave its
feature.** There are four — `NoteService`, `LabelService`, `SettingsService`
and `DeviceNameService` — and a module publishes only its service, so no
repository is reachable from a widget.

**A slice has a fourth part where it touches the wire: its `RecordHandler`**
([ADR-0023](../../../doc/adr/0023-records-route-to-their-domain.md)). It is the
only class in the feature that knows a record exists — what the kind is
called, where the record lives, how its payload turns into JSON — and the
service declares how a record of that kind is applied and assembled by
binding both onto it in one call. The module builds it, registers it and
holds the closure that unbinds it. See
[`record-gateway.md`](record-gateway.md).

The reason is not tidiness. **A change and the promise to sync it have to
commit together** ([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)),
and before this layer existed that was an unwritten convention five
repositories each happened to remember: a caller that forgot lost the edit
silently, and no layer existed that could see both the write and its
publication. Now exactly one kind of class opens transactions, and it is the
same kind that says a record is owed.

`core/transactor.dart` is what it opens them with. `Transactor.run` is one
method backed by `AppDatabase.transaction`, injected so a service never
imports the database — business logic that can reach `AppDatabase` can reach
every table in the app — and so a test can prove a rollback without owning a
database. `DatabaseTransactor` also marks its zone, which is how code several
calls further down can tell that a transaction is open; `RecordGateway`
reads that marker and refuses to mark a record dirty outside one.

`NoteService` covers notes *and* documents. The two domains stay separate
locally ([`editor.md`](editor.md)), but they travel as one record
([ADR-0011](../../../doc/adr/0011-one-snapshot-per-note.md)), so no caller wants
one without the other and there is nothing for a second service to own.
`AuthService` predates the layer and is not one of the four: it owns the
session and the keyring rather than a table.

**One service holds another, once.** `LabelService` takes `NoteService`,
because purging a label strips its id from every note carrying it and that
is a note write. It calls `NoteService.touch`, the funnel's entry for a
change that happened in another table — the same one `addLabel` and
`removeLabel` use — inside the transaction the purge opens, so the marker,
the `note_labels` deletions and every touch commit together and the note
domain decides what a touched note owes the account. Open-coding that in the
labels domain meant re-deciding it:
the funnel queues only when a row actually changed, and `note_labels` has no
foreign key, so a row can name a note that no longer exists — which the
labels domain queued a record for, and there was nothing to assemble. The
dependency runs one way — nothing in the note domain holds a `LabelService`
— which is why `NotesModule` can build one before the other and no binding
is needed.

## Generated output lives in `lib/_gen/`

```yaml
trap:
  binds:
    - frontend/build.yaml
```

freezed and json_serializable write there, mirroring the source tree, via a
`build_extensions` override — see `build.yaml`.

## `device_info_plus` will not build against Android Gradle Plugin below 8.3

```yaml
trap:
  binds:
    - frontend/android/settings.gradle
    - frontend/android/gradle/wrapper/gradle-wrapper.properties
    - frontend/.fvmrc
```

It arrives transitively through `appflowy_editor`, so nothing in this repo
imports it and the failure reads as an unrelated build error in a package
nobody chose. That floor is why `android/settings.gradle` pins AGP 8.3.2 with
Gradle 8.4, against Flutter 3.32.0 in `.fvmrc`. That the versions are pinned
in the repository at all is
[ADR-0010](../../../doc/adr/0010-toolchains-pinned-in-repo.md); which
versions, and why not older, is this.

## A tooltip is not an accessible name

```yaml
trap:
  binds:
    - frontend/lib/auth/presentation/**
    - frontend/lib/notes/presentation/**
    - frontend/lib/settings/presentation/**
    - frontend/lib/sync/presentation/**
```

Flutter hands `tooltip:` to Android as
`AccessibilityNodeInfo.setTooltipText`, a field beside the node's content
description and never it, so a control whose only words are its tooltip
reaches a screen reader as "button" and nothing else. Thirty-six of them
shipped that way before `B012`.

The name goes on the icon — `semanticLabel:` on an `Icon`,
`semanticsLabel:` on a `Text` used as one — **beside** the tooltip, never
instead of it: the widget tests find controls with `find.byTooltip`, and
hover on web and Linux desktop is the tooltip's own job.

**Annotate inside the `icon:` slot, never around the button.** This is the
half that looks right and is not:

```dart
Semantics(label: 'Sync status', child: IconButton(...))   // two nodes
IconButton(icon: Semantics(label: 'Sync status', child: ...))  // one
```

`IconButton` wraps its result in `Semantics(container: true)`, which is a
node of its own; an annotation *above* that becomes a second node and the
button underneath keeps only what its own subtree contributes. The failure
reads correctly in a widget test that searches the whole tree and is still
anonymous to `uiautomator`. Inside the slot the annotation merges into the
button's node, which is where `SyncStatusIcon` carries a label and a value
together. `FloatingActionButton` is the same shape one layer out: it ends
in a `MergeSemantics`, so the outer node carries no `isButton` of its own
and only `SemanticsNode.getSemanticsData()` sees the merged view Android
is handed.

A control that appears once per row names the row's subject — the label,
the note, the device — rather than repeating a bare verb down a list, and
takes the fallback the row already draws for a subject with no text.

`frontend/test/notes/button_names_test.dart` walks six screens and fails on
any button whose name is empty; `tool/golden_path_check.py` then finds every
control by that name rather than by counting along a bar.
