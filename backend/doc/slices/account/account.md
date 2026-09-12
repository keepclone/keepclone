# account — the account, and what it holds

The account row, the key material hung off it, and the act of creating one.

```text
Account, AccountRepository            identity, and the seq counter
KeyMaterial, KeyMaterialService       the wrapped keys, stored and returned
RegistrationService                   creating an account, and its first key
RegistrationProperties                whether registration is open at all
AccountSequence                       has this account moved past a `seq`
AccountStorage.kt                     the two storage ports, declared here
AccountStorageService, …Controller    what the account holds, added up
StorageCeiling                        whether a write fits the account's limit
AccountStorageProperties              the deployment's default limit, if any
```

## Why the line falls here and not around `auth/`

The line between this slice and `auth/` is **the account and what it holds**
against **what may reach it**. An account's key material is a document the
account owns; an API key or a device token is a credential that proves
somebody may ask for it. That is why `AccountKey` and `Device` sit together
in `auth/` beside the `OpaqueSecrets` that issues both, and why the URL
space says `/auth/keys` and `/auth/devices`
([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md)).

An earlier layout named packages after tables — `account/` and `device/` —
and put the capability in a third with no data of its own. It produced a
package cycle, because the capability had nowhere to keep its rows and
reached into theirs.

## The blindness rule, here

Key material is stored and handed back and never read: it is wrapped, and
the server has nothing to unwrap it with
([ADR-0001](../../../../doc/adr/0001-server-never-reads-note-content.md),
`doc/encryption.md`). The column is a string to this slice.

**It is created once and replaced by a holder**, and both are enforced
without reading it: `create` inserts on conflict do nothing, `replace`
updates a row that has to exist, and a zero affected-row count is what
raises `KeyMaterialExistsException` or `KeyMaterialMissingException`. An
`existsById` followed by `save` would look equivalent and would not be —
neither transaction sees the other's uncommitted row, so two devices
adopting one keyless account would both succeed and the later one would
strand the records the earlier one had already sealed.

## Whether an account may be adopted is read off `last_seq`

`create` refuses an account that has ever written, with
`AccountHasRecordsException`. Fresh keys there open none of what is already
stored, and the create semantics above make that first adoption permanent.

**It reads `accounts.last_seq` and never the log.** Counting rows in
`sync_snapshots` would answer the same question and is what this slice must
not do: it owns the `accounts` table and reaches `sync` through nothing
([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md)), and
looking inside a snapshot is what
[ADR-0001](../../../../doc/adr/0001-server-never-reads-note-content.md)
forbids outright. The counter on the account's own row answers a stronger
question — "has this account ever allocated a sequence" — from a column this
slice already has in hand.

The check runs **before** the insert, so an account that has written is
refused whether or not the slot is free.

**`restore` is the same write without that guard**, for the one state the
guard would otherwise trap: an operator restored a backup that did not carry
`account_key_material`, and a device that still holds the keyring is putting
it back. The server cannot tell that call from an adoption — both fill an
empty slot on an account with records, and only the client knows which
keyring it is holding — so the two have separate routes and the claim rides
the route. `restore` still creates and never replaces.

## The port this slice publishes about `last_seq`, and what it locks

`AccountSequence.hasAdvancedSince(accountId, observedSeq)` is the whole of
what another slice may ask about the counter: one account the caller already
named, one boolean back, and no way to walk it into a number.

**Answering it takes a lock, and that is the point of it.** It reads the
account row `for no key update` and holds it until the caller's transaction
ends, so no sequence can be allocated between the answer and whatever the
caller does on the strength of it. `attachment/` uses it as a
compare-and-swap over the account as a whole before deleting blobs a device
has decided are unreferenced
([ADR-0014](../../../../doc/adr/0014-attachments-as-content-addressed-blobs.md),
rail 3); an unlocked read would answer truthfully and let a push commit in
the gap, which closes that race *nearly*.

`for no key update` and not `for update` deliberately. It is the mode
`push`'s own `update accounts set last_seq = …` takes, so the two conflict
and a sequence cannot be handed out while it is held; and it leaves `for key
share` alone, which is what any insert referencing this account acquires, so
an insert is not queued behind a caller of this method. That is why it is a
native query rather than JPA's `PESSIMISTIC_WRITE`, which can only render
`for update`. An upload of a *new* blob is queued behind it all the same,
on purpose: it asks the ceiling below for room first, and that takes the
same lock.

A caller that reads it outside a transaction gets an honest answer and no
lock at all, because the lock is released with the statement. That is the
one way to use it that quietly means nothing, which is why it is written
down here as well as on the method.

## The ceiling, and what it locks

`StorageCeiling` answers whether a write fits the account's storage limit
([ADR-0035](../../../../doc/adr/0035-an-accounts-storage-is-bounded.md)).
`sync/` asks it for each record a push would store and `attachment/` for
each blob an upload would add, and nothing else asks: the two purges, blob
collection and key material never do, because they are how an account gets
back under, and a ceiling that could refuse them would have no exit.

**The limit is two columns on the account row**, `storage_limit_bytes` and
`storage_limit_until`, both nullable and written by nothing in this
application — an operator sets them by hand, and a hosted plan will
([ADR-0036](../../../../doc/adr/0036-a-hosted-plan-is-a-blind-signed-entitlement.md)).
The row's limit applies while it is set and its `until` has not passed;
otherwise `keepclone.account.storage.default-bytes` does; otherwise nothing
does, which is the default. The figure it is compared with is the one
`GET /account/storage` answers, asked of the two ports below, so a refusal
reads nothing the server did not already hold.

**Answering it takes the row lock `AccountSequence` takes**, `for no key
update`, and holds it until the caller's transaction ends. Two writers
racing for the last of the room each read the figure without the other's
uncommitted row, so an unlocked check would tell both of them yes; with the
lock the second waits until the first has stored what it was told fits, and
then finds the room spent. Push already holds its advisory lock and takes
the same row lock again a moment later to allocate a sequence, so it waits
on nothing new; an upload of a new blob now waits behind another one, and
behind a collection.

That makes the transaction part of the contract, and `roomFor` is
`Propagation.MANDATORY` rather than `AccountSequence`'s plain
`@Transactional`: a caller outside one would be answered and released in
the same statement, and would store on the strength of a lock it no longer
held. Here that fails loudly instead.

**Nothing added always fits.** A write that adds no bytes — a push whose
snapshots are all already stored, an upload of a blob the account already
holds — is never refused however full the account is, and takes no lock.
Counting a replay would refuse the pusher's own retry after a lost ack; the
writers exclude those bytes before they ask.

## Two ports this slice declares and does not implement

`SnapshotStorage` and `BlobStorage` are in `AccountStorage.kt`, and their
implementations are in `sync/` and `attachment/`. **That is the reverse of
every other port on this side**, where the provider publishes the class and
the reacher imports it — `AccountSequence` above is the ordinary shape.

The question is this slice's: a quota is a fact about an account, so what an
account holds belongs where the account is. Neither answer is. And the
ordinary direction is not available in either case:

```text
account -> attachment    closes a cycle: attachment -> account already exists
account -> sync          the first arrow ever pointing into sync/
```

Declaring the ports on the asking side leaves both arrows pointing at
`account/` and nothing pointing into `sync/`
([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md),
2026-09-10). `AccountStorageService` asks both and sums, and is the only
place the total is computed — a third kind of stored thing is a third port
and one more term, not a rewrite of the question.

**Nothing at a call site says any of this**, which is why it is here, on
both other slice pages, and in the KDoc. A later reader "tidying"
`SnapshotStorage` into `sync/` restores the cycle, and only `cairn arch
check` would say so.

The figures themselves stay blind: each side sums a column it keeps beside
what it describes, and neither statement names `content_json` or `bytes`
([`../../architecture/persistence.md`](../../architecture/persistence.md)).
Key material is counted by neither — it is one row an account cannot work
without, and refusing an account for the size of its own keyring would not
be a quota.

## What a change here obliges

**An endpoint takes the account from `AuthenticatedDevice`**, never from a
path variable or a body. Every query filters by `account_id`, and isolation
must not be a filter somebody can forget.

**Registration being closed is checked in one place.** `RegistrationPolicy`
is what `server/` asks and what the controller enforces; a second reading of
the property would drift from it.
