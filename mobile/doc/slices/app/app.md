# app — the composition root, and what it routes on

```text
lib/main.dart          opens the core's packed library, starts the core
                       over the keystore and a database path, and routes
                       on the phase
test/                  the routing, over the shared fake
```

## What it owns and why the boundary is where it is

The entry point and the widgets directly under it. Everything that talks
to the core is [`core`](../core/core.md)'s, and this slice reaches it
through `lib/core/**` and nowhere else: no crate is named here, no
database is opened here, and nothing here talks to a server.

The slices this tree grows — `notes`, `auth`, `sync`, `settings`,
mirroring the client's — arrive with the features they are for, and each
will reach `core` through the same port this one does.

## Routing is on the phase, and on nothing else

`Command.start` settles which of the three phases the device is in, and
`CoreEvent.phaseChanged` carries a move, so a route change costs no
round trip. What each route draws is `F111` through `F116`; what is
there is a probe, and it is what proves the bridge answers.

**The listener goes on before `Command.start` is sent.** That command is
also what re-announces the status and every unacknowledged notice, and
there is no way to ask for those again but a second `Command.start`.
