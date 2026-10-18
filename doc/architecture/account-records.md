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
meanings below.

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
label and no name is lost. A device holding a record the settings do not
point at merges its entries into the one they do and then deletes it from
the account: its rows carry names, and a name the account removed may not
survive in a record nobody reads. A tombstone for such a record is merged
into the adopted record before it is forgotten, so a write another device
made into it is not lost either. Two devices creating an account's first
label at the same moment is rare enough that nothing more is spent on it.

The merge writes the losing record's **entries**, not its changes. A cut
keeps the change each peer holds at the record's frontier, so a history
imported into the adopted record would sit exactly there and survive the
cut that follows; the entries are replayed through the record's own rules
instead. The adopted record then owes a cut of its own, because replaying
an entry can put a `purged` over a name it still held
([`history.md`](history.md)).

#### Only the record's creator takes it off the account

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/account_records.rs
```

Every device merges a record the settings do not point at, because no
entry may be lost; the DELETE is the creator's alone. The one write that
can ever name a record in the settings is the one its creator made in the
transaction that created it, so a creator whose own settings name another
record knows its own lost, by an order no later write reopens. Any other
device may be reading a pointer written before that creator's row arrived
— a push whose settings row is refused while the record's own row is
stored leaves exactly that gap for a pass — and a deletion cannot be taken
back. Two devices each deleting the record the other has adopted takes
every label off the account, which is what the rule prevents. A record
whose creator never syncs again keeps its rows, which is the case of a
device that is gone rather than a new one.

The `id_key` is generated once per account and **never rotates**
([ADR-0020](../adr/0020-key-management.md)) — deriving from a key that could
change would move the account's entry point. It comes from the account's
keyring, so two accounts derive different settings ids. What that does and
does not expose is in [`doc/security.md`](../security.md).

## Settings

The pointer record, and the account's own setting: where the label set
lives, where device names live, whether the recovery kit has been saved,
and how long a record stays quiet before its edit is sealed
(`snapshot_cadence_seconds`, 5 by default). How long the trash keeps a
note is not here: it is Keep's seven days, fixed, a notes rule
([ADR-0013](../adr/0013-deletion-via-tombstone-and-purge.md)), and a
record still carrying a `trash_window_days` key is read past.

Each pointer is **absent until the thing it points at exists**, and each
setting is absent until somebody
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

**A copy this device cannot read costs it the settings, never the notes.**
Every screen and every edit reads this record — the cadence, the labels
behind every view, the recovery-kit prompt — so a stored copy whose bytes
no longer decode (a fault in the stored page, or a defect that wrote what
it cannot read back) reads as a missing row: the defaults, no labels, no
device names. Refusing instead would stop the list, every edit and every
sync on that phone for good, because nothing from the server can be merged
into bytes that do not decode. A write of the settings is still refused while
the copy is unreadable, since it would land on those bytes or reuse change
ids the account already holds. The next sync that reaches the server
replaces the copy with every row the account holds of the record, as a
fresh device's first fetch reads it; an account with no row of it leaves
none. A settings change this device had not synced yet is lost, and the
person's log says so once — there is no copy of a setting to review, as
there is of a note. How the engine does it is
[`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md#an-unreadable-settings-record-is-set-aside-and-fetched-again).

### An unpredictable id is not an anonymous one

```yaml
trap:
  binds:
    - core/crates/keepclone-crypto/src/record_ids.rs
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
bug. Each entry is one text value (`active:<name>`, `merged:<id>`, …), so
two deltas writing one label settle on one whole entry.

**A rename against a trash ends trashed under the typed name.** A rename,
a trash and a restore each cut the record, and an exit flush that has
not pulled holds such a record back for the next pass rather than send
the edit as a delta. So two of them made on two devices before either
syncs meet in a rebuild on the device that syncs later, never as two
deltas — leaving the app right after the change included. There the
label's name and state merge one
by one against the entry that device started from: each takes that
device's value where it changed it, and the cut's otherwise
([ADR-0018](../adr/0018-records-on-the-wire.md), "The labels record").
"errands" renamed "chores" on one phone and trashed on the other ends
`trashed:chores` on both, whichever syncs first, and a restore brings
"chores" back. Whether a label ends active or trashed never depends on
the sync order or on a peer number; which of two typed names survives a
rename against a rename follows the later sync.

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

**A purge is final.** The entry also gets a marker that nothing ever
clears, so a rename another device made before it saw the purge cannot
bring the label back: every device reads that id as purged whatever the
entry says, and whichever device finds a name there writes the marker's
state back. Deleting for good, renaming and renaming a device each cut the
record's history, so the name that was there is in no row the account
keeps. Trashing a label, restoring one and creating the name of a
trashed one cut the labels record too, though they remove no name, for
the rebuild above ([`history.md`](history.md)).

## Device names

**Device names are a record** for the same reason everything else is: a name
like "work laptop" is personal data, so the server never sees one. The devices
screen joins what the server knows (identity, last seen, which row is this
device) to what only the account can read (the names). Like labels, the record
is a map merged per entry, because two devices renaming while offline must not
clobber each other.
