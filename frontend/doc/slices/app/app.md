# app — the composition root

Three files: `main.dart` starts the app, `app.dart` wires the modules and
holds the sign-in gate, `account_bootstrap.dart` gets a fresh account to the
point where the modules have something to read.

## Why its edges are wide

It reaches every slice, and through more than their published modules. That
is what a composition root is: `app.dart` constructs the four modules in
dependency order — settings, notes, auth, sync — flattens their providers
into one `MultiProvider` and disposes them
([ADR-0022](../../../../doc/adr/0022-features-are-modules.md)), and to do
that it has to build the things a module takes as arguments.

`account_bootstrap.dart` is the wider half. It runs before the modules
exist, so it reaches stores and repositories directly — the session store,
the keyring, the snapshot queue — and that is the reason `app` may see
`data/` in slices where nothing else may.

**It wires, it does not implement.** A rule that starts living in `app.dart`
belongs in the module of the slice it is about.

## The gate

There is no router
([ADR-0009](../../../../doc/adr/0009-no-router-until-needed.md)). The
sign-in gate is a `ValueListenableBuilder` on `AuthService.session` here,
and every other screen is a plain `Navigator` push from the list or the
editor. That is why a screen counts as a slice's published surface: another
slice pushes it.

## What a change here obliges

**Module construction order is dependency order**, and it is stated in
`app.dart`. Settings is first because the other three read the account's
pointers through it. Moving a construction changes what is available to the
ones after it, and the failure is a null at startup rather than a compile
error.
