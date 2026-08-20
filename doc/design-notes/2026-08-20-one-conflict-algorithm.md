# One conflict algorithm, and the case that is not a conflict

- **Area**: system
- **Date**: 2026-08-20
- **Occasion**: re-preparing `F013` after `B010`, `F012` and `U001` landed

## The question

`F013` was written before the mechanics under it existed, and carried a step
that had not been examined since: *recover the overwritten side of an inbound
fork from retained history*. Preparing it again asked whether that step is
still the right shape. It is not, and working out why turned up a second
thing that is also not right.

The frame the session kept returning to: **there should be one algorithm.**
Mine and theirs, resolved the same way every time. If the design needs four
special cases, the design is wrong, not the reader.

## What is actually there

Every conflict copy in the client is written by one function,
`NoteService._writeConflictCopy`, and three callers reach it. A fourth
situation is detected and nothing is done about it.

| trigger | where "mine" lives | "theirs" | one algorithm? |
|---|---|---|---|
| the outbox gate: a queued row is stale | the outbox row | the pulled version | yes |
| a version lands under an open editor | the note's tables | the held version | yes |
| the account deleted the note while this device was away | the outbox row | a deletion | yes |
| a version arrives whose parent is not the head it replaces | **nowhere** | — | **no** |

So the algorithm *is* already one thing — theirs stays the note, mine becomes
a copy carrying `forkedFrom`, the user is told and never asked. What varies
is only where "mine" is found: the outbox, or the domain tables.

The fourth row is the odd one, and the reason is not that its resolution
differs. It is that **this device has no "mine"**. The divergence happened
between two other writers; nothing written here is at risk. Every attempt to
handle it therefore has to answer "which device recovers it, and how often",
and every answer is a special case — a replaying device meets the same old
divergence again and would mint another copy, forever.

## Why the fourth case exists at all

Not because two people edited one note. Because of a gap:

```text
D2: pull            -> head is a
                        D1: push v2 (parent a)   <- lands in this gap
D2: gate: parent a == head a, fine
D2: push v3 (parent a)                           <- stale, and D2 obeyed
                                                    every rule it has
```

One network round trip. D2 checked, and the answer was stale by the time it
wrote. A stale parent is therefore **not** evidence of a broken client: our
own client can produce one.

This is the gap a compare-and-swap closes in every ordinary store. Here it
was left open — not because it must be, but because the parent was put inside
the ciphertext (ADR-0027 §1) and no plaintext equivalent was put beside it.

That makes the fourth case **accidental complexity**. Conflict handling is
essential: two devices, one note, time apart. The gap is not.

## Rejected on the way

- **Recover from retained history** (`F013` as written). `records:fetch`
  serves newest-per-record only, so it means a `pull` from a rewound cursor,
  which also rewinds the device's server-side pull position. And ADR-0027
  already rejected "put the loser in history" for a reason that applies
  here too: invisible until a history browser exists.
- **Let our version win, and purge theirs.** Mechanically possible —
  `snapshots:purge` skips a record's newest seq, so it needs our new version
  pushed first. Rejected on three grounds: the "proof" that the other client
  misbehaved is not proof (see the race), auto-purging a version is the
  supersession compaction ADR-0016 reserves for the user, and "ours wins
  sometimes" is a second rule, which is the thing being removed.
- **Copy the history into fresh record ids.** The record id is additional
  authenticated data, so every version would have to be decrypted and
  re-encrypted; the client holds no history to do it with; and ADR-0027 §4
  rejects duplication outright as fabricating two independent pasts.
- **Handle it: recover only when this device authored the head.** One column
  on `record_heads` would make it correct and duplicate-free. Rejected as
  paying rent on accidental complexity — it manages the gap rather than
  closing it.

## What was decided

**Close the gap instead of handling it.** A push names, per record, the `seq`
it expects that record's newest version to be; the server compares it under
the advisory lock it already takes and refuses that record's group otherwise,
through the rejection channel that already exists. `seq` is the server's own
plaintext column and the device's pull cursor already implies the same fact,
so nothing new is learned about the account. A refusal routes into the
resolution the client already has: pull, re-gate, keep both.

Two things follow:

- the client-side gate stops being a courtesy the writer extends and becomes
  a rule the account enforces
- an inbound anomaly stops being something a compliant client can produce, so
  it is **reported and not repaired** — and ADR-0027 §2's promise that `F013`
  recovers the overwritten side is retired rather than built

What that check cannot prove is that the pusher *read* the version it named;
a client can pull honestly and then write a payload claiming a parent it did
not use. That is fabricated provenance, and no blind server detects it. It is
the same boundary ADR-0001 accepted the day the server stopped reading
content. The overwritten text still sits in the note's retained history
either way — there is no supersession compaction (ADR-0016) — so what is
given up is the automatic recovery path, not the data.

## The second thing: a copy's past

`forkedFrom` is not only provenance. ADR-0027 §4 has a history view walk past
the copy's root and follow it into the original's versions, because pre-fork
versions belong to both notes and are stored once. It then accepts that
purging the original leaves the pointer dangling, "benignly".

That word is wrong, and not only for the inbound case. Somebody who copies a
note assumes the copy is whole and the original is disposable. It is not:
deleting it destroys versions that exist nowhere else, silently.

Preserving them is a feature, not a correction — it needs a record that is
deleted but whose versions are retained because something the server cannot
see depends on them, and storage the user can neither see nor reclaim.
Redefining the promise away — a copy's history simply starts at the fork —
was the cheaper alternative and would have cost the lineage nobody has yet.

**Decided: keep the mechanism, make the deletion loud.** Tell the user what a
delete takes with it and how many notes it affects, and let them decide. It
keeps the software small and stops it implying something untrue.

## Three smaller decisions, all `F013`'s

- **Keep-one resolves onto the original record.** "Keep theirs" trashes the
  copy; "keep mine" writes the chosen text as a new version of the original
  and trashes the copy. Both outcomes land on the record that owns the
  history, so the survivor keeps its whole past, `forkedFrom` never dangles
  as a result of a user decision, and the copy is always the thing that goes
  away. The new version is honest — it is the edit the user just made.
- **The marker is derived, except for one bit.** Show it while a live
  counterpart exists and the conflict has not been dismissed. Then keep-one
  clears it by itself, and the trash undo brings both the note and the
  marking back — the undo undoes the decision, not only the trashing. Only
  "keep both" needs a stored bit, because nothing else about the two notes
  changes.
- **One field carries both, and the title is left alone.** A nullable
  `copy_cause` on the note (`edited_in_two_places` | `deleted_elsewhere`),
  set when the copy is written and cleared by "keep both". It names the two
  kinds truthfully — `F012`'s restored notes are not conflicts and stop being
  called them — and it retires `NoteService._conflictedTitle`, which today
  rewrites text the user wrote and never asked to have rewritten.

And **no merge affordance**: no diff, no three-way merge, no apply-this-change
button. A diff would have to run over the editor's document structure, and a
merge UX nobody can use confidently is worse than three clear buttons.

## Outcome

```yaml
decisions:
  - the fourth case is closed, not handled: the server enforces the gate
  - an inbound anomaly is reported, never repaired
  - a dangling forkedFrom is a cost the user is told about, not a benign one
  - keep-one resolves onto the original record
  - a copy's identity is a field on the record, not a rewritten title

adr_revisions_owed:
  - ADR-0027 §2  by B022 — retire "recoverable ... which is F013's job"
  - ADR-0027 §4  by F061 — "benign" becomes "loud"
  - ADR-0027 §4,§5 by F013 — keep-one onto the original, the copy's mark,
                             and what the review surface does

tasks:
  - B022  created — server refuses a push that raced another device
  - F061  created — say what deleting a note takes from its copies
  - F013  re-scoped — the review surface only

still_open:
  - whether parent_change_id should ever be a plaintext column, which would
    let the server check ancestry rather than only position. Not needed for
    B022 and a real metadata trade; ADR-0027 records three rejected
    alternatives and this is not among them.
  - whether the trash's own expiry and "empty the trash" raise F061's
    warning or are exempted from it.
```
