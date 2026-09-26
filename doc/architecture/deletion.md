# Deletion

Two stages, easy to confuse
([ADR-0013](../adr/0013-deletion-via-tombstone-and-purge.md)):

**Trashing** is an ordinary edit that sets `trashed_at` inside the note —
*when* the note was trashed, not merely that it was. The server learns
nothing special, every device picks it up through normal sync, and restoring
during the trash window (7 days by default, a setting in the settings record)
clears the stamp and keeps the note's history.

Trashing is also what **discarding** an empty note is. Backing out of a note
that was just created and never written in puts it in the trash and says so,
the way Keep does; it is a client behaviour with no mechanism of its own,
because the edit it produces is an ordinary trashing that converges and is
purged like any other.

The window runs from that stamp, and this is a place to be careful: every
device runs its own timer, so the clock has to be a property of the note that
they all read out of the same converged document. `updated_at` looks like it would do
and does not — it means *last edited*, so unlinking a label from a trashed
note, or the rewrite that deleting a label for good forces, would quietly
grant it another seven days. **A note with no `trashed_at` is a live
note**; absence is the only way a live note is expressed, so nothing else is
read into it.

**Purging** happens when a client observes the window has elapsed.
`DELETE /sync/records/{recordId}` drops every row and writes a tombstone —
`deleted = true`, no content — in one transaction. The tombstone goes once
every active device's cursor is past it, and an account with **no** device
left is the same rule with an empty set: nobody is waiting, so it goes then
too. That is why an inactive device is eventually signed out
([ADR-0003](../adr/0003-opaque-per-device-tokens.md)) — otherwise a phone in
a drawer pins every tombstone forever — and why signing the *last* one out
does not strand them instead. A device coming back to such an account enrols,
re-reads the log from the start and finds the deletion by absence, so the
tombstone was never its evidence.

Correctness never depends on the purge running. Deletion converges through
the trashed note; the purge is garbage collection. That is also what
makes the window safe to change: between one device shortening it and another
pulling the settings record, the two disagree about when a note comes due,
and nothing rests on their agreeing. Shortening asks first, naming how many
trashed notes the new window has already expired.

**Resurrection.** A device offline past the trash window with an unpushed
edit will otherwise bring the note back. On reconnect the client pushes
edits for notes the fresh pull still knows about and re-creates the rest
under new UUIDs — never silently discarding them, never silently undoing a
delete. It restores rather than asking, and says afterwards how many notes
it affected: what it would be asking about is a choice this decision has
already made either way, and a modal in front of someone who has just signed
back in would leave the edits in limbo until they answered. The core's
engine does this when a note's tombstone arrives while the device owes an
edit of it, unless the note is in this device's trash, and when a rejoin's
re-read of the log drains without naming a note the account had
([`sync-loop.md`](sync-loop.md)). An edit pushed after the purge,
before the device pulled it, is refused `record_deleted` while the
tombstone lives, so it stays owed and comes back the same way
([`wire-contract.md`](wire-contract.md)). Once the tombstone is collected
a push under the id would reach the server unrefused, which is the case
this paragraph began with; but a tombstone is collected only past every
enrolled device's cursor, so the device still owing that edit is one that
was signed out, and a rejoined device pushes nothing until its re-read
has found the purge.

## A nearby timestamp is not the timestamp

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/model.rs
    - core/crates/keepclone-core/src/application/views.rs
```

Trash retention was measured from `updated_at` because trashing happened to
stamp it, so the two agreed on the day the code was written and nothing held
them together afterwards: any later write to a trashed note silently
restarted its seven days. Where a deadline is derived from a time, the record
has to carry *that* time — `trashed_at` — rather than one that usually
resembles it.
