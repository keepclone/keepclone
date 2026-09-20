---
id: ADR-0042
kind: decision
title: The phone's TLS is rustls on ring, with the platform verifier
area: build
status: accepted
built: full
decided: 2026-09-20
rationale:
  - id: r1
    kind: empirical
    claim: >-
      On an API 36 emulator, `rustls` with `rustls-platform-verifier`
      accepts a certificate chaining to a CA the person installed in the
      OS's user trust store; `dart:io`, which is what `package:http` is
      on a phone, refuses it, because it links its own root bundle and
      reads neither the Android trust store nor the app's
      `networkSecurityConfig`. For a self-hosted product that difference
      decides the route. Measured in spike `U007`.
  - id: r2
    kind: empirical
    claim: >-
      Moving the provider from `aws-lc-rs` to `ring` takes `aws-lc-sys`
      and `cmake` out of the dependency graph and 1.5-2.3 MB off the
      stripped library on every ABI — 16% to 26% — with no measured
      difference in what the TLS stack reaches or accepts. Measured in
      spike `U007`.
  - id: r3
    kind: logical
    claim: >-
      Filling the core's `Http` port from the shell would have to reach
      the platform's own HTTP client on each phone to arrive at the same
      trust decision, so it buys a method channel plus a Kotlin and a
      Swift component rather than saving them; and a Dart callback that
      cannot answer becomes a Rust panic rather than an error, which a
      port whose only failure is `Unreachable` cannot absorb.
  - id: r4
    kind: empirical
    claim: >-
      The verifier builds its own `TrustManagerFactory` rather than the
      config-aware default, so the app's declared trust anchors never
      reach it. With the app declaring `<certificates src="system" />`
      only, the platform's client refused a user-installed CA and the
      core's rustls client accepted it. Narrowing trust — pinning,
      system roots only, per-domain rules — is therefore only possible
      inside rustls. Measured in spike `U007`.
  - id: r5
    kind: preference
    owner: user
    claim: >-
      That loss of control is accepted and wanted: a self-hoster's own
      CA working without the person configuring the app is the feature.
      The cost is that whoever can install a CA on the phone can
      intercept the connection, and what they then see is the device
      token and the request metadata — never note content (ADR-0001).
alternatives:
  - name: reqwest on rustls with aws-lc-rs, as the lock resolves today
    rejected_because: >-
      The same trust behaviour for more C: `aws-lc-sys` and a `cmake`
      invocation per ABI in the graph, a second native toolchain to pin,
      and a larger library on every ABI. Nothing was measured that it
      buys back.
  - name: the core's Http port filled from Dart, as the browser will fill it
    rejected_because: >-
      r1 and r3. `dart:io` carries its own roots, so reaching the
      person's own trust decision means reaching the platform's HTTP
      client through a method channel — on Android and again on iOS —
      and the bridge turns a callback that cannot answer into a panic.
      The shape stays right on the web, where `fetch` really does
      inherit the platform's trust, and that is where it is kept.
refines:
  - ADR-0038
  - ADR-0010
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0042
binds:
  - core/Cargo.toml
  - core/crates/keepclone-sync/**
  - core/bindings/flutter/**
---

# ADR-0042: The phone's TLS is rustls on ring, with the platform verifier

The core keeps its own TLS on phones. `reqwest` over `rustls` with the
`ring` provider, and `rustls-platform-verifier` for the roots. The shell
packs the verifier's Android component and hands the core a JNI context
before the first request; the provider installs itself where the client
is built, so no shell has to remember it.

## What a person can connect to

| The server's certificate | What the person does |
|---|---|
| issued by a public CA, Let's Encrypt among them | nothing; it works |
| issued by their own CA, or self-signed by one | install that CA in the OS's user trust store, once, on the phone |
| neither of those | the handshake fails, and stays failed |

There is no in-app "trust this certificate anyway", and none is planned.
A waiver reachable from a settings screen is worth more to whoever wants
to read the traffic than to the person who owns the notes, and installing
a CA is a step the OS already guides someone through.

Plain `http://` is a different question and not TLS's business, and the
answer is that it works. Measured from a release build on API 36, with
the app declaring neither `usesCleartextTraffic` nor a
`networkSecurityConfig`: a `GET` through the core's own client to a
plain `http://` server answered `200`. Android's cleartext policy binds
the platform's own stacks — `HttpURLConnection`, `OkHttp`, WebView, and
anything else that reads the network security configuration — and the
core is not one of them: it opens its own sockets from Rust, as it does
for TLS, and the same independence that makes ADR-0042's trust
behaviour possible makes the cleartext policy miss it too.

So nothing has to be declared for a `http://` base URL to reach a
server, and nothing prevents one either. Whether the product *offers*
one is a separate decision this record does not take.

## Why

A keepclone server is somebody's own machine, and the certificate in
front of it is often issued by a CA that person installed on their phone
themselves. The route that honours that without the person configuring
the app is worth more than the route that builds first — and it is not
the route that looked like it would.

Filling the core's `Http` port from the shell was the expected answer: it
is the shape the browser needs anyway, and it looked like it would
inherit the platform's trust store. On Android it does not. `dart:io`
links its own BoringSSL with its own roots and consults neither the
system store nor the user store nor `android:networkSecurityConfig`, so a
private CA is refused however the phone is configured. Reaching the
platform's trust decision from Dart means reaching the platform's own
HTTP client — `HttpURLConnection` on Android, `URLSession` on iOS —
through a method channel, on every request, written twice. That is more
platform code than keeping TLS in the core, not less. The bridge adds a
second reason: an `impl Fn(T) -> DartFnFuture<U>` argument is assumed
infallible, so a Dart side that cannot answer — the isolate going away on
the way out, which happens on every app exit — panics instead of handing
the core an error it could turn into `Unreachable`.

`rustls-platform-verifier` reaches Android's trust manager for the price
of two things that have to be right once: the Kotlin component the crate
ships as an AAR inside `rustls-platform-verifier-android`, and an
`init_with_env(&mut env, context)` call before any networking. Missing
either is a handshake failure at runtime, not a build error.

`ring` over `aws-lc-rs` is then free. It drops `aws-lc-sys` and `cmake`
out of the graph — one fewer C toolchain to pin, per ABI — and takes
about a fifth off the stripped library, with the same behaviour in every
case measured.

## What this costs

**The app cannot narrow its own trust.** The verifier builds its own
`TrustManagerFactory` over a `KeyStore` instead of the config-aware
default the framework installs, so the app trusts the user store whether
or not it declared `<certificates src="user" />`, and
`android:networkSecurityConfig` does not reach the core's requests at
all. Pinning, or a system-roots-only mode, would have to be built inside
rustls.

That is the trade, and it is accepted in this direction on purpose: the
self-hoster's private CA is the case this product exists for, and it
arrives with nothing to declare. What it buys the other side is that
whoever can install a CA on the phone — an employer's device management,
somebody with the unlocked handset — can stand in the middle of the
connection. What they see there is the device token and the shape of the
traffic: when a request went, how large it was, which account it
authenticated. Not note content, which is sealed before it reaches the
transport and stays sealed on the far side
([ADR-0001](0001-server-never-reads-note-content.md)).

**The browser is unaffected.** `keepclone-sync`'s `Http` port stays as it
is, and the browser's adapter fills it with `fetch`, which is where that
shape belongs.

## To change

The provider is two lines of crate features plus the install beside the
client that uses it. The verifier is the expensive half: dropping it
means deciding where roots come from instead, and any answer other than
the platform's store has to explain how a person's own CA gets in.

## Relations

Refines [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md),
which puts one Rust core under a Flutter shell on phones and names the
phone build chain — the Android cross build and the C in `reqwest`'s TLS
— as the part still to be proven. This settles which TLS that is, and
therefore what the core needs from the shell at start-up.

Refines [ADR-0010](0010-toolchains-pinned-in-repo.md): the provider
choice is what the Android build pins. Choosing `ring` removes `cmake`
from the set of things that have to be held at a version, and adds the
verifier's AAR coordinate, which is resolved out of the crate rather than
from a public repository, to the things that do.

## Where the evidence is

Every number and every trust result above was measured in spike `U007`,
on an API 36 emulator against a private CA and a TLS terminator, across
three routes. Its `50-result.md` carries the routes, the stripped sizes,
the trust table and the traps whoever builds the chain will hit. The
roadmap store is not in this repository; `roady task path U007` locates
it.
