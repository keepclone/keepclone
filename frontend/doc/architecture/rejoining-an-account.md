# Rejoining an account

A device signed out of the account its database is still bound to has to
re-read the log from zero. Why that is so is in the root
[`doc/architecture/sync-loop.md`](../../../doc/architecture/sync-loop.md);
what is client-shaped is here.

**The pull position is auth's to drop, not sync's.** `AuthService.enrol` is
the only place that can tell a device rejoining an account it was signed out
of from an ordinary restart — a restart goes through `restore()` and never
reaches it — so it is where the cursor row is deleted, through
`LocalAccountData` rather than by reaching into sync's table. What enrolment
does about work this device never delivered — anything in
`record_snapshots` or `scheduled_snapshots` — is to write a mark
(`rejoin_reconciliation` in `key_value`) and drop the position anyway. The
mark is durable because the pass it asks for may be finished by a later
flush, or a later launch, than the one that started it. Its value is the
account it was written for, so a mark that somehow outlived the wipe an
account switch performs names an account the database is no longer bound to
and is ignored — enrolment elsewhere empties every table first, but this pass
re-creates notes and hands them to the push, which is not a thing to do on a
probability.

**The binding is the signal, so every path that leaves a device signed in
writes it.** Enrolment reads `account_id` in `key_value` and does one of two
things: bound to the account enrolling, it rejoins as above; anything else —
another account, or **no account at all** — it wipes before binding. An
unbound database holding rows is one something wrote into after it was
emptied, and nothing says whose they are
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md),
2026-09-14). That is safe only because nothing signed in is ever left
unbound: `restore()` binds an unbound database to the restored session's
account before sync starts — the state a process killed between a sign-out's
clear and its session drop comes back in — and a sign-out that fails after
the clear binds it again ([`auth.md`](auth.md#signing-out)). Without the
restore's binding, that device would fill from the pull unbound, and a later
revocation followed by enrolling into the same account would read as a
first enrolment and wipe the undelivered work a revocation keeps on purpose.
A database bound to *another* account is left alone by `restore()`:
reconciling is enrolment's, and a restart does not enrol.

**`RejoinReconciler` is the pass, and `SyncEngine` runs it between the pull
and the push.** Three things around it are load-bearing and none of them is
in the reconciler:

- Everything owed is assembled first (`RecordGateway.flushAll`), so the
  branch being classified is entirely in the outbox rather than partly in
  the debounce buffer.
- `_pullAll` starts at zero while the mark stands, and reports whether it
  *drained* — an empty page, not the cursor-did-not-advance rail. A re-read
  resumed halfway would hand the pass a log it had only seen the end of, and
  a pass on a partial reading would call every record it had not reached
  deleted. Until one reaches the end the flush returns without pushing.
- `_applyAll` skips what the re-read would destroy: a version at or below its
  record's head, and a tombstone for a record with rows still in the outbox.
  The first would overwrite an undelivered edit in the domain tables; the
  second would drop that edit's row along with the record, before anything
  could keep it as a note of its own.

The reconciler itself only subtracts: the records `record_heads` says the
account had, minus the records the re-read delivered, is what the account has
deleted. Most of those carry nothing — they are notes this device had only
read — and the ones that carry a branch are the edits it never delivered.

What that costs is the domain's to say. `RecordHandler.resolveDeleted` is
handed the record and its branch, if any, and returns the records it is
finished with; sync drops exactly those and leaves the rest alone.
`RecordHandler.prepareDeleted` is asked first, outside the pass's one
transaction, and what it returns is what `resolveDeleted` is handed: a note
takes the branch away from an edit that is itself a trashing, and seals the
pictures of every copy it will restore
([`attachments.md`](attachments.md#a-copy-gets-pictures-of-its-own)). Its
default keeps nothing and names nothing, which is why a labels record missing
from the log is not deleted — only a note is ever dropped outright, and a
merged set the account has moved past is republished
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md),
[ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md) §3).
