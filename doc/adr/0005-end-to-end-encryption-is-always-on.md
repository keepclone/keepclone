---
id: ADR-0005
kind: decision
title: End-to-end encryption is always on
area: encryption
status: accepted
built: full
decided: 2026-07-31
revised: [2026-08-02]
rationale:
  - id: r1
    kind: logical
    claim: >-
      `enc` lives in the envelope in the clear, so a per-note choice
      tells the server which notes are the sensitive ones — one landmark
      per note. The metadata leaks the rest regardless: labels live in
      one shared record and rank strings order everything.
  - id: r2
    kind: logical
    claim: >-
      An account-level switch is not a boolean. Flipping it re-encrypts
      every record, must survive an app kill while siblings observe a
      half-converted account, and leaves two payload paths, two test
      suites and two failure modes permanently.
  - id: r3
    kind: logical
    claim: >-
      The want behind an opt-out — readable data on a machine you own —
      is served by a decrypting replica that pulls, decrypts and projects
      into its own schema. The design already supports it, because such a
      replica is just another device.
  - id: r4
    kind: preference
    claim: >-
      Onboarding must not grow. Account creation generates the key
      material and prompts for nothing, so "open the app and start
      writing" survives; what replaces a gate is a standing prompt to
      save the recovery kit — a data-loss risk surfaced as one.
    owner: user
alternatives:
  - name: A per-note encryption choice
    rejected_because: >-
      `enc` is in the clear, so the setting itself marks the sensitive
      notes — one landmark per note, the failure ADR-0018 worked to
      remove. What people usually mean by it is per-note locking, which
      is client-side and orthogonal.
  - name: An account-level opt-out
    rejected_because: >-
      A switch that re-encrypts or decrypts an entire account has to
      survive an app kill while other devices sync, and it costs two
      payload paths and two failure modes forever for a preference almost
      nobody exercises twice.
# Reverse edges are derived, never written:
#   bin/cairn adr graph ADR-0005
binds:
  - frontend/lib/core/crypto/**
  - frontend/lib/sync/domain/sync_codec.dart
  - doc/encryption.md
  - doc/security.md
derives_from: [ADR-0001]
detail:
  - doc/encryption.md
  - doc/security.md
---

# ADR-0005: End-to-end encryption is always on

Every account is end-to-end encrypted. There is no switch, no per-note choice,
and no plaintext mode.

## Why not a per-note choice

`enc` lives in the envelope in the clear — it has to, for the envelope to be
self-describing. So a per-note setting tells the server *which* notes are the
sensitive ones. That is the exact failure [ADR-0018](0018-records-on-the-wire.md)
worked to eliminate when it derived the settings record id rather than using a
constant: it would trade one landmark for one per note.

It leaks through metadata regardless. Labels live in one shared record and
rank strings order everything, so a "secret" note is visible in the label set
and in the ordering whatever its own payload looks like.

The feature people usually mean by this is **per-note locking** — hide it from
the list, require a biometric to open it. That is local privacy against someone
holding your unlocked phone, it is entirely client-side, and it is orthogonal
to this decision. Worth building eventually, worth never conflating with
encryption.

## Why not an account-level opt-out

This ADR previously said encryption was opt-in, on the grounds that a
self-hoster on their own WireGuard network may prefer readable data on a
machine they own. The need is real; making it a setting was the wrong way to
serve it.

A switch is not a boolean. Flipping it re-encrypts or decrypts every record in
the account, which must survive an app kill, a flat battery and a phone call,
while other devices sync concurrently and observe a half-converted account. It
also means two payload paths, two sets of tests and two failure modes,
permanently, for a preference almost nobody exercises twice.

Anyone capable of running a self-hosted encrypted notes server is capable of
storing a recovery kit. And the underlying want — *readable data on the
server, as insurance against losing a key* — is better served by something
this design already anticipated.

## Readable server-side data is a replica, not a mode

A **decrypting replica** pulls like any client, decrypts with the account's
key, and projects into its own Postgres. ADR-0018 already noted such a replica
"is just another device"; this decision promotes it from a footnote to the
sanctioned answer.

It enrols with an API key and a passphrase like any other client
([ADR-0019](0019-api-keys-not-passwords.md)), which means it appears in the
device list and can be revoked. It holds the account's keys, so it is as
sensitive as a phone, and it is a separate deployment nobody has to run.

Designed, not built.

## The envelope stays

Everything already leaves the device as `{"v":1,"enc":…,"data":…}`, written by
`SyncCodec`, and the server stores it without opening it
([ADR-0001](0001-server-never-reads-note-content.md)). Turning encryption on
is a client-only change: a codec that names its suite in `enc` and puts
ciphertext in `data`. The version marker keeps its original purpose — letting a
client distinguish "encrypted with something I do not understand" from
"corrupt" — which is what makes a future suite change tractable.

`enc: "none"` remains a legal value of the format, used by fixtures and tests.
No account writes it.

## Cost accepted

- **Losing every copy of the key means the notes are gone.** There is no
  operator escape hatch and there will never be one
  ([ADR-0020](0020-key-management.md) rules out escrow).
- **Onboarding does not grow**, which took deliberate design. Account creation
  generates the key material and prompts for nothing, so "docker compose up,
  open the app, start writing" survives intact. What replaces the gate is a
  standing prompt to save the recovery kit — a data-loss risk, surfaced as
  one, rather than a wall in front of the first note.
- **Nothing on the server is human-readable**, including for our own debugging.
  The replica is the answer to that too.
