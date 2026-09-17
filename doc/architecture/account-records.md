# The account's own records

Three records belong to the account rather than to any note: its settings,
its label set, and its device names. Between them they are how a fresh device
finds its way in, which is why the entry point is described here too.

**On the wire each is a map document, merged per key by the CRDT**
([ADR-0018](../adr/0018-records-on-the-wire.md),
[ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)):
two devices setting different keys both keep theirs, and two setting the
same key converge on one value, by Loro's order (Lamport clock, then peer).
No timestamp is compared anywhere: there is one merge rule, the CRDT's.
In the core each record is a `MapRecord` read through a view of the
document crate — `Settings`, `Labels`, `Devices` — which gives the keys the
meanings below. The Flutter client does not sync until F100.

## Finding records without reading everything

`pull` is a cursor scan, so a fresh device would otherwise decrypt a whole
account before rendering anything. `POST /sync/records:fetch` takes a list of
ids, and the settings record's id is **derived** — `HKDF(id_key, "settings")`,
rendered as a version-4 UUID — so any client computes it without a lookup, and
it is shaped like every other id in the account.

Bootstrap: derive the settings id → fetch it → read the labels and devices
record ids from inside it → fetch those → render the shell → stream the
rest. A fetch that finds no settings is a new account, and writes nothing.
The labels record id is random per account and appears only inside
encrypted settings, which is the id actually worth hiding.

### Two devices can each create the record a pointer names

The labels and devices records get their random ids on the device that
first needs one, and the pointer is written in the same local transaction.
Two devices doing that before either syncs point the settings at two
records, and the settings map keeps one pointer. **The first id a device
sees stays**: a device whose own record lost merges its entries into the
one the settings point at — same ids, and the maps merge by key — so no
label and no name is lost. The losing record is forgotten if it never left
the device; one the server already holds stays there, unread, rather than
being deleted, since a third device may have written into it. Two devices
creating an account's first label at the same moment is rare enough that
nothing more is spent on it.

The `id_key` is generated once per account and **never rotates**
([ADR-0020](../adr/0020-key-management.md)) — deriving from a key that could
change would move the account's entry point. It comes from the account's
keyring, so two accounts derive different settings ids. What that does and
does not expose is in [`doc/security.md`](../security.md).

## Settings

The pointer record, and the account's own two settings: where the label set
lives, where device names live, whether the recovery kit has been saved, how
long a trashed note is kept (`trash_window_days`, 7 by default) and how long
a record stays quiet before its edit is sealed
(`snapshot_cadence_seconds`, 5 by default). Each pointer is **absent until
the thing it points at exists**, and each setting is absent until somebody
changes it; a row carries only the keys its edit set or removed, so one
that does not name a key leaves it alone — and a build predating a key
cannot delete the account's pointers or reset its settings.

**The record is still not written until something changes it.** Reading a
setting returns the default over a missing row and writes nothing, and
choosing the value already in force writes nothing either — an account that
has only ever looked at the settings screen still has no settings record. A
record every account holds from its first moment would be its lowest
surviving sequence, and the easiest one on the server to point at
([`doc/security.md`](../security.md)).

**The theme is deliberately not here.** Light, dark or follow-the-system is a
property of the device, as Keep has it: a phone can be dark while a desktop
is light, and forcing one device into the other's theme is the wrong
behaviour. It lives in the client's local key/value storage, appears in no
payload, and survives signing out — this record is scoped to *the account's*
settings ([ADR-0018](../adr/0018-records-on-the-wire.md)).

**`recovery_kit_saved` only ever goes false → true.** It records an
*answer* — nothing can verify that a kit reached a safe place — so it
belongs to the account rather than to a device, which is why it rides here
instead of in local state: answering on one device stops the prompt on all
of them. **Nothing ever writes `false`**: the settings view can mark the kit
saved and has no way to unmark it, so the map's merge has only `true` to
converge on, and no concurrent write can reopen a question the user already
settled.

### An unpredictable id is not an anonymous one

```yaml
trap:
  binds:
    - frontend/lib/settings/domain/**
    - frontend/lib/core/crypto/**
```

The derived settings id was rendered as bare hex while every other record id
was a v4 UUID, so a host with a dump could pick it out of any account with
`where record_id not like '%-%'` — the value gave nothing away, the shape
gave everything. It now derives into a v4. Any future derived identifier has
to be indistinguishable in *form* from the ones around it, not just in value.

## Labels

One record holds the whole label set, as a map from id to entry, and devices
**merge** rather than overwrite it: union by id, and per entry one value by
Loro's order. Two devices creating labels concurrently produce different
ids, so both survive.

An entry is `active(name)`, `trashed(name)`, `merged(<id>)` or `purged`, so
**an id always resolves** — there is no missing-label state to mistake for a
bug. Each entry is one text value (`active:<name>`, `merged:<id>`, …), so a
rename and a concurrent trash of one label settle on one whole entry rather
than a name from one and a state from the other.

**Two active labels with one name become one.** Two devices creating
"work" offline leave two ids with that name; whichever device reads both
first keeps the lowest id active and writes the other `merged:<lowest id>`,
and every device picks the same one, so notes carrying either id show one
label. Names match with case folded and `ß` read as `ss`; accents are not
stripped, so "Café" and "Cafe" stay two labels. Notes reference labels by id, which is what makes renaming one small
write rather than a rewrite of every note carrying it.

Deleting a label is two steps. **Trashing** hides it from the drawer, the
label list and every note without rewriting a single one — the ids they hold
simply stop resolving to a name, which is exactly what makes it reversible.
**Deleting it for good** turns the entry into a bare `purged` marker and
strips the id from every note carrying it, aliases included; that is the
expensive rewrite, done once, because the user asked for it.

## Device names

**Device names are a record** for the same reason everything else is: a name
like "work laptop" is personal data, so the server never sees one. The devices
screen joins what the server knows (identity, last seen, which row is this
device) to what only the account can read (the names). Like labels, the record
is a map merged per entry, because two devices renaming while offline must not
clobber each other.
