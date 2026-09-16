---
id: ADR-0009
kind: decision
title: No router until there is a navigation need
area: client
status: accepted
built: full
decided: 2026-07-31
revised: [2026-09-16]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The app is a notes list, an editor and a sign-in gate. `go_router`
      earns its place when there is a real navigation need — deep links,
      web URLs, nested routes — not for a third screen.
alternatives:
  - name: go_router with typed routes and the auth gate in its redirect
    rejected_because: >-
      It is the right shape once there is a navigation need, and
      configuration without one until then. Written down as the way in
      rather than as a rejection.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0009
binds:
  - frontend/lib/app.dart
---

# ADR-0009: No router until there is a navigation need

Plain `Navigator` plus a conditional in `app.dart`. Auth
gating is a `ValueListenableBuilder` on `AuthService.session`, not a
redirect.

## Why

The app is a notes list, an editor, and a sign-in gate. `go_router` earns
its place when there is a real navigation need — deep links, web URLs,
nested routes — not for a third screen.

## To change

Adopt `go_router` with typed routes via `go_router_builder`, and move the
auth gate into its `redirect` so an unauthorized user lands on the login
screen and returns to where they were headed afterwards.

## Revisions

- **2026-09-16** — [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md) refines
  this: the DOM shell has a router and URLs from its first screen — web
  URLs were the trigger named above — and the Flutter shell, now phones
  only, keeps the rule until a navigation need of its own arrives.
