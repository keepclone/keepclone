---
id: ADR-0022
kind: decision
title: Every feature is a module that wires itself
area: client
status: superseded
built: full
built_note: >-
  binding on new work; two features have a module and the rest get one
  when they are next touched
decided: 2026-08-03
revised: [2026-09-16]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      The periodic sync produced this. Its interval, timer, `ApiClient`,
      `SyncEngine` and its policy for a failed sync all lived on a widget
      state in `app.dart`, so the feature had no scope in which to state
      its four preconditions — two were enforced only as a side effect of
      a widget being keyed on the session, and two not at all.
  - id: r2
    kind: logical
    claim: >-
      None of that is fixed by moving code into a folder. It is fixed by
      the feature having an owner and the composition root having nothing
      to implement — the concern could not be tested without a widget
      tree, because its guard was a widget tree.
  - id: r3
    kind: logical
    claim: >-
      The service owns the transaction boundary, because it is the only
      thing that sees both the write and its publication. A repository
      holds rows and queries and is not reached from outside its feature.
alternatives:
  - name: Wiring every feature in the composition root
    rejected_because: >-
      It leaves the composition root implementing what the feature should
      own, which is exactly where the preconditions went missing.
  - name: A visibility rule forbidding features to name each other
    rejected_because: >-
      That is not the question this settles. A module publishes what
      callers need, including a repository if that is the honest answer.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0022
binds:
  - frontend/lib/app.dart
  - frontend/lib/auth/**
  - frontend/lib/notes/**
  - frontend/lib/settings/**
  - frontend/lib/sync/**
  - frontend/doc/architecture/layers.md
detail:
  - frontend/doc/architecture.md
---

# ADR-0022: Every feature is a module that wires itself

Each feature folder — `notes/`, `auth/`, `sync/`, `settings/` — has one
class that builds the feature, publishes what the rest of the app may use,
and disposes what it built. `core/module.dart`:

```dart
abstract class Module {
  List<SingleChildWidget> get providers;
  void dispose();
}
```

That is the whole interface. The rest is what it obliges:

- **A module builds its own parts** in its constructor — repositories,
  services, cubits, and the wiring that holds them together.
- **It takes what it needs from other modules as constructor arguments**:
  the other module, or one thing out of it. Those arguments are the
  feature's dependency list, in one place, readable in one line at the
  call site.
- **`providers` is its public API** — itself, plus anything a caller should
  reach with `context.read<…>()`. What is not on the list is the feature's
  own business.
- **`dispose()` tears down what the constructor built**, and nothing else.

`app.dart` constructs the modules in dependency order, flattens their
providers into one `MultiProvider`, and disposes them. It wires; it does
not implement.

## Why

The periodic sync is the case that produced this. Its interval, timer,
`ApiClient`, `SyncEngine` and its policy for a failed sync all lived on a
widget state in `app.dart`, so the feature had no scope in which to say
what must be true before a flush may start. It had four preconditions and
could state none: a session and a keyring were enforced only as a side
effect of a widget being keyed on the session, and "no flush already
running" and "not disposed" were not enforced at all. The concern could not
be tested without a widget tree, because its guard *was* a widget tree, and
two of three callers reached past it to the engine.

None of that is fixed by moving code into a folder. It is fixed by the
feature having an owner, and by the composition root having nothing to
implement.

`AuthService` is most of a module already: it builds the vault and the
stores, takes its dependencies in one constructor, publishes the session,
and disposes. Giving it the interface is a small change to something that
was arrived at anyway.

## What this is not

**Not a visibility rule.** A module publishes what callers need, including
a repository if that is the honest answer. The question it settles is what
a feature consists of, needs and offers — not what anyone is forbidden to
name.

**Not a layer.** `data/ domain/ presentation/` inside a feature is
unchanged; the module sits above them and wires them.

**Not the backend's problem.** Spring wires its own beans, and
package-by-feature already puts one service at the front of each package.
That holds for *wiring*, and
[ADR-0025](0025-backend-slices-own-their-tables.md) adds what it does not
cover: which slice owns which table, and how one is reached from another.

## Cost accepted

- **One more class per feature**, which has to stay in step with what the
  feature contains.
- **The provider context is global.** Anything in `providers` is reachable
  from anywhere, so what goes on the list is a real decision — which is
  the point of the list being explicit.
- **Scoped lifetime stays the module's problem.** Sync's stack exists only
  while a session does, so `SyncModule` builds and releases it as the
  authentication state changes. The interface says nothing about that, and
  deliberately does not try to.

## To change

Cheap. Delete the interface and keep the classes; nothing about the wire,
the schema or the widget tree depends on it.

## Revisions

- **2026-09-16** — Superseded by
  [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md). The modules
  were the Flutter tree's wiring, and that tree's underside is deleted when
  the shell is re-plumbed. The core has crates and the shells have
  components; what a feature consists of is decided again there, and the
  service that owns a transaction is the shape most likely to survive.

- **2026-08-10** — What a feature *consists of* got a shape, which this
  decision had deliberately left open.

  A feature is `presentation → domain → data`, and the domain layer is a
  **service**: it holds the business rules, orchestrates the repositories,
  and owns the transaction boundary. A **repository holds rows and queries**
  and is not reached from outside its feature — not by another feature, and
  not by a widget. Its `providers` publish the service.

  The transaction is what forced it. A change and its publication have to
  commit together
  ([ADR-0016](0016-snapshot-cadence-and-retention.md)), and only whoever
  orchestrates both can say so; today the rule is an unwritten convention
  that five repositories each happen to remember. A widget listening to a
  repository's stream is the same mistake read the other way — presentation
  reaching past the business layer into storage.

  The feature's fourth part is its **record handler**
  ([ADR-0023](0023-records-route-to-their-domain.md)), the one class in it
  that knows a record exists. The module builds all four, binds the service
  to the handler, and disposes them.

  Two modules exist so far. This does not make the other features urgent; it
  says what they will look like when they are next touched.
