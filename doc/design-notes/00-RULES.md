# Design notes

Thinking that has not settled: a question drawn, argued and closed, with
the principles, decisions and tasks it produced named at the end.

A note here is about keepclone: the wire, the keys, the editor, the
client. One file, `YYYY-MM-DD-<slug>.md`, with an `Area` field from
[`../areas.yml`](../areas.yml) and an `Outcome` block naming what it
produced and what stayed open.

A note records what was thought in its session; its argument and its
outcome are not rewritten afterwards. Fixing a reference whose target
moved, or a small slip found later, is fine. When its premises change,
its line here says so and names the note that replaces it.

- [`2026-08-20-one-conflict-algorithm.md`](2026-08-20-one-conflict-algorithm.md)
  — why concurrent-edit resolution is one algorithm, why the inbound
  case is not one of its cases, and what a copy loses when the note it
  forked off is deleted.
- [`2026-09-07-crdt-assessment.md`](2026-09-07-crdt-assessment.md) — what a
  CRDT would buy over keep-both, why it needs no fork-tolerant wire, the
  block identity AppFlowy does not persist, and why the answer is still no.
  **Premises changed** on 2026-09-16: three of its four costs went with
  the Rust core, and the 2026-09-16 note takes the CRDT.
- [`2026-09-10-attachments-as-blobs.md`](2026-09-10-attachments-as-blobs.md)
  — where a note's attachment reference lives and what the server may
  count. **Outdated in part**: its dedupe, orphan collection and note hold
  are replaced by the 2026-09-13 note.
- [`2026-09-12-blind-signed-entitlements.md`](2026-09-12-blind-signed-entitlements.md)
  — how a hosted plan reaches a server that must not know who paid: the
  three integrations weighed, the payment and renewal cycle, and why the
  join between plane and account is removed rather than guarded.
- [`2026-09-13-attachments-simplified.md`](2026-09-13-attachments-simplified.md)
  — why a refused attachment turned into five forks, the three couplings
  behind it, and what replaced them: one note per attachment, explicit
  deletes, a note that never waits for its bytes, and a full copy on every
  device.
- [`2026-09-15-web-as-a-supported-target.md`](2026-09-15-web-as-a-supported-target.md)
  — what a browser cannot hold and what follows: one storage, the backend
  serving the build, a held tab, and why the Argon2 unlock stays on the
  main thread with a worker as the fallback. **Outdated in part**: the
  Flutter web build it describes is replaced by a DOM client in the
  2026-09-16 note; what a browser cannot hold still stands.
- [`2026-09-16-one-core-thin-shells.md`](2026-09-16-one-core-thin-shells.md)
  — why the web client is a web page and not a canvas, the Rust core two
  shells consume, where the boundary sits, an editor backend of our own,
  the CRDT taken this time and why, deltas with checkpoints on the same
  blind log, and what padding a delta costs.
- [`2026-09-17-account-records-and-the-causal-graph.md`](2026-09-17-account-records-and-the-causal-graph.md)
  — what the document model buys an account record, why a name cannot
  leave its history without cutting the whole record, and the per-key
  registers that would not have that property at the price `r11` rejects.
- [`2026-09-17-the-identity-a-change-carries.md`](2026-09-17-the-identity-a-change-carries.md)
  — what a peer id stamped per edit session costs, measured; the five ways
  to bound it and why a stable per-device id wins; and what that durable
  pseudonym exposes to an attacker holding both the keys and the data.
- [`2026-09-20-shell-over-the-core-the-cut-and-the-order.md`](2026-09-20-shell-over-the-core-the-cut-and-the-order.md)
  — what stands between the Flutter shell and the core, the three kinds
  of state and which of them a shell keeps, an application API shaped as
  messages so the web client consumes it unchanged, a new tree instead of
  a strangled one, and the spikes and order the work is built in.
- [`2026-09-20-working-over-the-bridge.md`](2026-09-20-working-over-the-bridge.md)
  — one slice of the app driven through `flutter_rust_bridge` and what it
  cost: the three changes walked file by file, the keystroke round trip
  and the iteration loop measured, `freezed` taken on two readings of the
  same event, the `linux/` runner refused, and the application API
  proposed as commands in and one event enum out.
- [`2026-09-20-the-same-slice-through-a-worker.md`](2026-09-20-the-same-slice-through-a-worker.md)
  — the same slice behind a `postMessage`: twelve message types crossing
  unaltered, the `.d.ts` the build itself writes, the actor thread and its
  runtime gone with nothing in their place, the crossing measured cheaper
  than the bridge's, the whole-document write per keystroke measured
  thirty times worse in wasm, and the open note no pass pushes.
- [`2026-09-26-sync-off-the-command-path.md`](2026-09-26-sync-off-the-command-path.md)
  — why a sync pass holds the whole account across its network waits,
  what the person pays for it, the four ways out and why the pass is
  parked on one actor rather than moved to a second writer, and the
  five defaults that settle it.
