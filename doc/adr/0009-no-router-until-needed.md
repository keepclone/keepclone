# ADR-0009: No router until there is a navigation need

- **Status:** Accepted
- **Decided:** 2026-07-31

Plain `Navigator` plus a conditional in `presentation/app.dart`. Auth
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
