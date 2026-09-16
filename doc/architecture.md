# Architecture

How keepclone works as a system: the data model, the sync protocol, and the
properties that hold them together. Described **once, here**, because every
one of these decisions spans both sides of the wire. A note is **one row per
version**, and the server cannot read any of them:

```
device A  --push-->  [ append, assign seq ]  --ack(seq range)-->  device A
device B  --pull(cursor)-->  [ rows after cursor ]  ------------>  device B
```

That is the entire protocol. Everything below is a consequence.

> **Implementation status.** Both sides implement this, end to end: a note
> edited on one device reaches another and is applied there.
> [What is not built yet](architecture/scope-and-limits.md) lists what remains.

> **Direction, 2026-09-16.** The pages below describe what is built. Four
> decisions redraw the client and the note's rows, and only the first has
> begun — the core stands, without a note or a shell yet
> ([`core/doc/architecture.md`](../core/doc/architecture.md)):
> one Rust core with a DOM shell and a Flutter shell
> ([ADR-0038](adr/0038-one-rust-core-and-a-shell-per-platform.md)), a note
> as a CRDT document of our own
> ([ADR-0039](adr/0039-a-note-is-a-crdt-document-of-our-own.md)), notes
> syncing as encrypted deltas with checkpoints on the same blind log
> ([ADR-0040](adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)),
> and padded note payloads
> ([ADR-0041](adr/0041-note-payloads-are-padded.md)). The protocol drawn
> above survives all four; "one row per version" becomes one row per delta
> or checkpoint. The argument is in
> [`design-notes/2026-09-16-one-core-thin-shells.md`](design-notes/2026-09-16-one-core-thin-shells.md).

| Page | What you will find there |
|---|---|
| [Records](architecture/records.md) | What a record is: one snapshot per note, the id shape, the payload envelope, the four kinds, and where a note's order is kept |
| [The account's own records](architecture/account-records.md) | Settings, labels and device names — the three records that belong to no note, and the derived id a fresh device starts from |
| [The wire contract](architecture/wire-contract.md) | The log's six columns, the opaque envelope, what a push answers with, and the four calls an attachment reaches its blob store through |
| [Versioning](architecture/versioning.md) | The payload format generation and its four reader rungs; the API version floor and the 426 that enforces it |
| [The sync loop](architecture/sync-loop.md) | The order a flush does things in: pull before push, the quarantine, the outbox gate, forks, live editors, echo suppression, rejoining |
| [Deletion](architecture/deletion.md) | Trashing, the retention window, the purge and its tombstone, and what happens to an edit made after the delete |
| [History and retention](architecture/history.md) | Which versions survive, when a snapshot is taken, and the two purge endpoints |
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
  core: the facade a shell sees, the two bindings, storage on both targets
- [`doc/adr/`](adr/) — the decisions, and why they were made
- [`doc/prototype.md`](prototype.md) — product scope and what is out of it
- [`doc/security.md`](security.md) — what the server can and cannot learn
