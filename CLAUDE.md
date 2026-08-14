---
applyTo: "**"
---

# keepclone

An offline-first, self-hosted notes app (a Google Keep alternative).

```
frontend/   Flutter client (Android, web, Linux desktop)
backend/    Sync server (Spring Boot + Kotlin + Postgres)
```

Stack-specific rules live in `frontend/CLAUDE.md` and `backend/CLAUDE.md`.
Those load when you open files in those directories — read the relevant one
before working there rather than assuming this file is the whole story.

## Start here

- `README.md` — what this is, current status, known gaps
- `doc/adr/` — decisions that are settled, and why (start at its README)
- `doc/architecture.md` — the system: data model, sync protocol, wire
  contract. An index; each scope has its own file under `doc/architecture/`
- `doc/prototype.md` — product scope, and what is deliberately out of it
- `doc/security.md` — the threat model and what the server can learn
- `doc/encryption.md` — the key hierarchy, and what wraps what
- `doc/recovery.md` — how an account survives a lost device
- `doc/roadmap/` — the single backlog: what is open, and what runs next
  (`doc/roadmap/bin/roadmap.py next`)
- `frontend/doc/architecture.md`, `backend/doc/architecture.md` — how each
  component is built; both are indexes into an `architecture/` folder beside
  them

Cross-cutting design lives at the repo root because nearly every decision
here spans both sides of the wire; the sync model is described once, in
`doc/architecture.md`. Component docs cover only what is local to that
stack.

## Interaction

- **The user is an experienced developer.** Skip the basics. Explain
  language mechanics (Dart futures/streams, Kotlin nullability) only where
  they actually bear on the code at hand.
- **Present real decisions as decisions.** Where a fork has genuine
  trade-offs, give 2-4 options with honest pros and cons plus a clear
  recommendation, rather than choosing silently. Where there is an obvious
  default, take it and say so.
- **Ground product claims in how Google Keep actually behaves**, since that
  is the reference this app is measured against.
- **Ask when a request is ambiguous**, particularly about intended behavior
  or target platform.
- **Explain what a new dependency buys** — and what it costs — before adding
  it.

## Code quality

- **Separation of concerns.** UI logic out of business logic, business logic
  out of storage.
- **Meaningful names, no abbreviations.** One concept keeps one name across
  layers, from database column to wire field.
- **Simple over clever.** Clever code bills the next reader.
- **Short, single-purpose functions**, ideally under 20 lines.
- **80-character lines**, both Dart and Kotlin.
- **Handle errors; never fail silently.** Decide what should happen. Being
  offline is an expected state in this project, not an error to surface.
- **Immutable by default.**
- **Build for testability.** Inject dependencies so they can be faked; a
  class that reaches for a global cannot be tested.

## Testing

- **Arrange-Act-Assert** (or Given-When-Then).
- **Prefer hand-written fakes over mocking frameworks.** Both sides of this
  repo do; match it.
- **Name tests after the behavior**, not the method: "a replayed push stores
  nothing new", not "testPush2".
- **Test the contract, not the internals.** Prefer driving the real boundary
  — an HTTP endpoint, a widget — over calling private methods.
- Cover domain logic, data access, and state management well.
- **Run the tests before claiming something works**, and report failures
  with their output rather than summarizing them away.

## Documentation

- **Explain WHY, not WHAT.** The code already shows what it does; a comment
  earns its place by giving the reason or the constraint.
- **Document the surprise.** If something took real effort to work out, put
  that where the next person will look for it. Both architecture docs have a
  "things that bit us" section for exactly this.
- **Write for the next reader, not the reviewer.** Never leave comments that
  narrate the change ("now uses X", "fixed to handle Y") — they are noise
  the moment they merge.
- **No comment that just restates the name.**
- **Keep docs true.** When behavior changes, fix the doc describing it in
  the same pass. A confidently wrong doc is worse than none.
- Document public APIs: what they expect, return, and throw.

## Decisions (ADRs)

Settled decisions live in `doc/adr/`, one numbered file each, indexed in
`doc/adr/README.md`. Read the index before starting work — every change
has to leave the recorded decisions intact, whatever part of the system
it touches.

- **Never change an ADR in isolation.** Decisions rest on each other: one
  ADR's reasoning routinely assumes what another one settled, whatever
  their numbers are. Before editing, re-read the index, name every ADR
  whose reasoning the change affects, and update those in the same pass.
- **Talk it through before writing it down.** An ADR records a decision
  that was argued, not one that was assumed. Bring the trade-offs and a
  recommendation, and settle them before editing files.
- **Superseding is bi-directional.** The old ADR gets `Superseded by
  ADR-NNNN` and keeps its reasoning — the record of why something was
  abandoned is the point. The new one names what it supersedes, so either
  file leads to the other.
- **Update the architecture docs in the same pass.** ADRs record what was
  decided; `doc/architecture.md` and the component docs describe what was
  built. When a decision changes, the description of the thing it decided
  changes with it.

## API design

Design from the caller's side; make correct use the easy use. Documentation
and examples are part of the design, not an afterthought.
