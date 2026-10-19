---
id: P001
kind: principle
title: The client is one core and a shell per platform; only pixels and input are written twice
area: client
status: accepted
decided: 2026-09-16
revised: [2026-09-20, 2026-10-19]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The server never reads note content (ADR-0001), so everything that
      needs the plaintext lives on the client: the document, search,
      merge, history, the sync engine, the keys. The client is therefore
      where the logic of this product concentrates, and a second
      implementation of it is the one place the product could diverge
      from itself.
  - id: r2
    kind: preference
    owner: user
    claim: >-
      A browser gets a DOM client and a phone gets a native one, because
      each behaves the way its platform's users expect and Google Keep
      is used from both. Nothing below the pixels is written twice for
      that.
  - id: r3
    kind: logical
    claim: >-
      Where a piece of logic sits is decided by one test: would it be
      the same on every platform? If so it is the core's: every rule
      about notes, sync and keys, what a view holds and in what order,
      the commands a screen accepts, and the theme's colours with the
      rules over them, such as what a note's colour paints. What
      differs per platform is a shell's: layout, gestures, the theme's
      tooling and the platform's inputs to it (which brightness shows),
      spacing and type, the editor's input layer, platform pickers, and
      a screen's own view state — what is selected, which sheet is
      open, where the focus is — held in the platform's own state
      library. What a shell never holds is a rule.
alternatives:
  - name: One specification, two or more clients kept in step by conformance tests
    rejected_because: >-
      Every wire, format or rule change lands twice and the suite is what
      keeps them honest; the sync engine and the crypto are exactly the
      code whose second copy diverges quietly.
  - name: One UI toolkit rendering on every platform
    rejected_because: >-
      That is the Flutter web build this project had, and a canvas is
      not a web page: no find in page, no native selection, no password
      manager, a multi-megabyte load. What a platform's users expect is
      a shell's job, and one shell cannot be every platform.
# Reverse edges are derived, never written:
#   cairn adr graph P001
binds:
  - mobile/lib/**
  - mobile/doc/architecture.md
  - doc/architecture.md
---

# P001: The client is one core and a shell per platform

Everything that would be the same on every platform is written once, in
a core every shell consumes natively. A shell renders the state the core
hands it, sends back the commands the user made, and keeps the state
that is only its own: what is selected, which sheet is open, where the
caret is. There is one shell per platform whose users expect something
different: a DOM client for the browser, and a native client for phones.

## Why this is a frame and not a decision

It settles where a question goes before the question is asked. A new
feature has a core half and a shell half, and the line between them is
not drawn per feature: the core half is whatever would be the same on
every platform, and it is always the larger half. A rule about notes that
finds itself in a shell is in the wrong place, whichever shell it is.

The blind server ([ADR-0001](../adr/0001-server-never-reads-note-content.md))
is what makes the frame necessary rather than tidy. A server that read
content could hold the logic once for every client. This one cannot, so
the client is the only place the product's rules can live, and two
clients with two copies of them is two products.

## What it does not say

Which language the core is in, how a shell reaches it, or how many shells
there are. Those are decisions
([ADR-0038](../adr/0038-one-rust-core-and-a-shell-per-platform.md) is the
first), and they can change under this frame. What cannot change under it
is a shell that carries a rule of its own.

Nor does it say a shell holds no state. A screen's view state is part of
reading input, and a state library is how a platform holds it; ADR-0038
names the three kinds of state and which of them a shell keeps.

## Revisions

- **2026-09-20** — r3's test asks whether a thing would be the same on
  every platform, where it asked whether it draws or reads input. The
  narrower test left a screen's own view state unplaced, and read
  strictly it put a second state container library into the core;
  ADR-0038's revision of the same day draws the line in full.
- **2026-10-19** — r3 names the theme's colours, and the rules over
  them, as the core's, and leaves the shell the theme's tooling (a
  Flutter `ThemeData`, a page's CSS variables) and the platform's
  inputs to it. Read by the same test: Keep's note palette, the shade
  an imported colour is moved to and the ink they are measured
  against are the same on Android and on the web, and a second copy
  would paint differently the day one changed (RFC025, answered e;
  ADR-0033 says where a note's colour is read). Spacing and type stay
  a shell's: fonts, text scale and touch targets differ per platform
  (ADR-0031).
