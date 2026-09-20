# app — the entry point, the screen, and the checks over both

```text
lib/main.dart          opens the core's packed library, then shows what
                       the core answers
test/                  the widget tree, with the core's answer injected
tool/measure/          the same question through the real library, on the
                       host, by path
```

## What it owns and why the boundary is where it is

Everything the shell has today. The app is one screen over one call, and
a boundary drawn now would be drawn around nothing: the slices this tree
grows — `notes`, `auth`, `sync`, `settings`, mirroring the client's —
arrive with the features they are for.

## The core is reached one way

Through `package:keepclone_core`, the generated Dart half of the binding.
Nothing here talks to a server, opens a database or names a crate: the
facade behind that package is the whole surface, and it is the core's
slice that owns both halves of it.

## Why `tool/measure/` is a root of its own and not under `test/`

`fvm flutter test` collects `test/` and only `test/`, and the check in
`tool/measure/` needs a library that a fresh checkout has not built. It
would fail the default suite for a reason that is not a defect, so it
lives outside the runner's reach and is asked for by name
(`fvm flutter test tool/measure`). It is owned all the same — "which
slice is this file in?" is a question about every file.

It is also what a desktop runner would otherwise have been for: driving
the real core from the host without a device. `linux/` was measured
against it and does not earn its keep.
