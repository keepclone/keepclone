---
id: P001
kind: principle
title: The client is one core and a shell per platform; only pixels and input are written twice
area: client
status: accepted
decided: 2026-09-16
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
      Where a piece of logic sits is decided by one test: is it drawing
      or reading input? If not, it is the core's. Layout, gestures,
      theming, the editor's input layer and platform pickers are a
      shell's; a screen's state, the commands it accepts and every rule
      about notes, sync and keys are not.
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
  - frontend/lib/**
  - frontend/doc/architecture.md
  - doc/architecture.md
---

# P001: The client is one core and a shell per platform

Everything that is not drawing or reading input is written once, in a
core every shell consumes natively. A shell renders the state the core
hands it and sends back the commands the user made. There is one shell
per platform whose users expect something different: a DOM client for the
browser, and a native client for phones.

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
