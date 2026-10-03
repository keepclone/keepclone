# The slice registries

Three registries, one per component, and one schema over all of them:

| Registry | Covers | Page |
|---|---|---|
| [`backend/doc/slices/`](../../../backend/doc/slices/README.md) | `backend/src/main`, `backend/src/test` | how the server is cut |
| [`core/doc/slices/`](../../../core/doc/slices/README.md) | `core/crates`, `core/bindings`, `mobile/packages/keepclone_core` | how the core is cut |
| [`mobile/doc/slices/`](../../../mobile/doc/slices/README.md) | `mobile/lib`, `mobile/test`, `mobile/tool/measure` | how the shell is cut |

The Dart binding package sits under `mobile/` and belongs to the
**core's** registry, not the shell's: it is the generated half of a seam
whose other half is a Rust crate. Where a package lives says where `fvm`
can run, not which component owns it.

The format is [`schema.yml`](schema.yml) beside this page, and
`cairn arch check` is what says a registry is still true — a field the
schema does not allow, two slices owning one path, a path no slice owns, a
port that no longer exists. The pre-commit hook runs it after `adr check`.

The registries live beside the code rather than here because the slices of
a component are local to it. What is shared is this schema and this page:
one format, so a tool reads all of them, and one place saying what the
word means.

The core's registry is a map where the other two are a rule: the check
opens `.dart` and `.kt` files and no `.rs`, so its `may_depend_on`
records what Cargo's crate graph enforces, and every path under its roots
is owned all the same.

## What the word means

In [C4](https://c4model.com) terms a registry is the **component** level,
one per container. This repository's own words differ and stay:

```yaml
C4 container:  a `component` here — one registry each: backend, core,
               mobile. The roadmap's `components:` field is
               a separate list, defined in the store's schema.yml
C4 component:  a slice — one directory in a registry
```

So `mobile` is a container with ten components in it, and this
repository calls those ten the shell's slices; `core` is a container
with eight. Reading a C4 diagram
against these registries needs that one substitution and nothing else.

## What a slice record says

```yaml
id:                   the directory's name, unique within its registry
title:                what it is, in a sentence
owns:                 path globs; together, a partition of the component
may_depend_on:        which other slices, through which ports, and why
approved_exceptions:  an import the rule refuses and we allow anyway
doc:                  the pages describing it, its own first
```

**The port is the half that makes the rule bite.** On the server a port is
one class — `DeviceDirectory.existing` — and on the client it is a surface:
every slice imports `sync/domain/**`, and nobody outside imports
`sync/data/**`. Both are visible in an import statement, so both are
checkable without an analyser, and `cairn arch check` does exactly
that: it reads every import under the source roots and reports the ones
`may_depend_on` does not permit. `cairn arch usage` reports the same
scan the other way round — how many imports go through each port, which
is what says whether forbidding one would cost a line or thirty.

**An edge is written once**, on the slice that reaches, exactly as
[`doc/adr/00-RULES.md`](../../adr/00-RULES.md) requires of a record. There
is no `depended_on_by`.

**Decisions are not listed here.** A slice learns which records govern it
from `cairn adr for <path>`, because the alternative — a list on every
slice — makes adding one decision an edit to eight files.

**Edges run one way.** Two slices that reach each other, directly or
through a third, are a design smell, and the rule is to remove it: one
slice owns the concept and the other reaches it through a port. T077 did
this for the shell's editor and sync, and the server's `account/` and
`auth/` cut came out of a package cycle
([`slices.md`](../../../backend/doc/architecture/slices.md)). A cycle
stays only for a real reason, written on the slice's page.

## Why there is nothing below this

The registry is the only persisted level between the component and the
code. Anything finer drifts, because nothing enforces it; the two things
that are actually enforced are the slice boundary and the compiler
([P004](../../../../cairn/doc/principles/P004-structure-not-storage.md): name the semantics,
type them, query them — and only what a query needs).

The shape is recursive anyway. A slice directory may hold child slice
directories in the same format, so a slice that outgrows one level can be
cut without inventing a second format. Nothing populates a second level
today.

## What the rule does not cover

`may_depend_on` governs the source roots. The test roots are owned — every
test file belongs to a slice, which is how "what governs this path?" stays
answerable for a test — but the dependency rule does not reach them.

A test constructs the collaborators of the thing it exercises. That is what
a test is; making each of those constructions a published port would fill
the registry with fixtures and say nothing about the architecture. The
client's test tree reaches into other slices' `data/` in eight places today
and the server's in three, and none of them is an architectural claim.
