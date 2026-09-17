# Architecture

How keepclone works as a system: the data model, the sync protocol, and the
properties that hold them together. Described **once, here**, because every
one of these decisions spans both sides of the wire. A record is **a row per
delta or checkpoint**, and the server cannot read any of them:

```
device A  --push-->  [ append, assign seq ]  --ack(seq range)-->  device A
device B  --pull(cursor)-->  [ rows after cursor ]  ------------>  device B
```

That is the entire protocol. Everything below is a consequence.

> **Implementation status.** The server and the core's sync engine speak
> this wire, proven live through the core's facade: notes, labels, device
> names and settings converge across two devices, a fresh device finds the
> account through the settings record, and a device back after the horizon
> keeps its edit as a copy. No shell syncs through the core yet — the shells
> are F099's and F100's — so the Flutter app does not sync today.
> [What is not built yet](architecture/scope-and-limits.md) lists what
> remains.

> **Direction, 2026-09-16.** The pages below describe what is built. Four
> decisions redraw the client and every record's rows; the core stands with
> the note document and the sync engine, and without a shell yet
> ([`core/doc/architecture.md`](../core/doc/architecture.md)):
> one Rust core with a DOM shell and a Flutter shell
> ([ADR-0038](adr/0038-one-rust-core-and-a-shell-per-platform.md)), a note
> as a CRDT document of our own
> ([ADR-0039](adr/0039-a-note-is-a-crdt-document-of-our-own.md)), every
> record syncing as encrypted deltas with checkpoints on the same blind log
> ([ADR-0040](adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)),
> and padded record payloads
> ([ADR-0041](adr/0041-note-payloads-are-padded.md)). The protocol drawn
> above survives all four. The argument is in
> [`design-notes/2026-09-16-one-core-thin-shells.md`](design-notes/2026-09-16-one-core-thin-shells.md).

| Page | What you will find there |
|---|---|
| [Records](architecture/records.md) | What a record is: one snapshot per note, the id shape, the sealed header, the four types, each a CRDT document, and where a note's order is kept |
| [The account's own records](architecture/account-records.md) | Settings, labels and device names — the three records that belong to no note, the derived id a fresh device starts from, the pointer two devices can race on, and one label per name |
| [The wire contract](architecture/wire-contract.md) | The log's eight columns, the opaque padded envelope, what a push answers with and refuses, how a checkpoint compacts its record and what a read sends, and the four calls an attachment reaches its blob store through |
| [Versioning](architecture/versioning.md) | The payload format generation and its four reader rungs; the API version floor and the 426 that enforces it |
| [The sync loop](architecture/sync-loop.md) | The order a pass does things in: pull before a checkpoint, when an edit is sealed, the exit flush, the quarantine, the outbox gate, a full account, echo suppression, the fork of a device behind the horizon, rejoining |
| [Deletion](architecture/deletion.md) | Trashing, the retention window, the purge and its tombstone, and what happens to an edit made after the delete |
| [History and retention](architecture/history.md) | Which rows survive a checkpoint's compaction, when a checkpoint is written, the ninety-day horizon a note keeps, when an edit is sealed, and the two purge endpoints |
| [Deployment](architecture/deployment.md) | The two images one `docker compose up` brings up, the two URL variables they are told each other by, which side sets the isolation and cache headers, and the two reverse-proxy layouts |
| [The slice registries](architecture/slices/README.md) | How each component is cut into slices, what a slice record says, and the C4 mapping the two registries share |
| [Scope and limits](architecture/scope-and-limits.md) | What a blind server costs, stated plainly, and everything that is designed but not built |
| [The trap format](architecture/traps/schema.yml) | How a trap is written so that `cairn context <path>` finds it: a heading, a `binds:` block, and the prose |

Component-local detail lives next to the code:

- [`frontend/doc/architecture.md`](../frontend/doc/architecture.md) — Flutter
  layering, the editor, state management
- [`backend/doc/architecture.md`](../backend/doc/architecture.md) — Spring
  layering, persistence styles, deployment
- [`core/doc/architecture.md`](../core/doc/architecture.md) — the Rust
  core: the facade a shell sees, the sync engine, the two bindings, storage
  on both targets
- [`doc/adr/`](adr/) — the decisions, and why they were made
- [`doc/prototype.md`](prototype.md) — product scope and what is out of it
- [`doc/security.md`](security.md) — what the server can and cannot learn
