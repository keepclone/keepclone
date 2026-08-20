# account — the account, and what it holds

The account row, the key material hung off it, and the act of creating one.

```text
Account, AccountRepository            identity, and the seq counter
KeyMaterial, KeyMaterialService       the wrapped keys, stored and returned
RegistrationService                   creating an account, and its first key
RegistrationProperties                whether registration is open at all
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

## What a change here obliges

**An endpoint takes the account from `AuthenticatedDevice`**, never from a
path variable or a body. Every query filters by `account_id`, and isolation
must not be a filter somebody can forget.

**Registration being closed is checked in one place.** `RegistrationPolicy`
is what `server/` asks and what the controller enforces; a second reading of
the property would drift from it.
