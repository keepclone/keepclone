# Security model

What this system protects, from whom, and — more usefully — what it does
not. Decisions behind it live in [`doc/adr/`](adr/README.md); this describes
the resulting posture in one place. How the keys themselves work is
[`encryption.md`](encryption.md), and what a user should do when something
goes wrong is [`recovery.md`](recovery.md).

> **Status: built.** The envelope, the blind server and key management all
> ship. Records travel as `aead-1`, the keyring is generated on the first
> device and never leaves one unwrapped, and record ids derive from its
> `id_key` ([ADR-0020](adr/0020-key-management.md)). Every account is
> encrypted, with no switch and no per-note choice
> ([ADR-0005](adr/0005-end-to-end-encryption-is-always-on.md)); the format is
> specified in [`encryption.md`](encryption.md). `enc: "none"` stays a legal
> value so an account's pre-encryption history still opens, but nothing writes
> one — `PlaintextSyncCodec` survives in the tests and nowhere else. What this
> posture does *not* cover is in "Still to build" below.

## The one property everything rests on

**The server never reads content** ([ADR-0001](adr/0001-server-never-reads-note-content.md)).
It stores, orders and distributes opaque blobs. It has no materialised copy
of a note, performs no merge, and runs no query that depends on plaintext.

That is what makes the rest of this document short: most questions about what
the server could learn have the same answer, which is "the size and the
timing, and nothing else".

## Three adversaries, three different answers

The distinction that matters most, and the one easiest to blur:

| | Passive: a stolen dump | Honest-but-curious: a host logging requests | Active: a hostile host |
|---|---|---|---|
| Read note content | No | No | No |
| Tell a note from a label from settings | No | **Yes**, by traffic pattern | Yes |
| Count records, see their size buckets | Yes | Yes | Yes |
| Withhold, roll back or reorder records | No | No | **Yes** |
| Serve modified client code (web) | No | No | **Yes — fatal** |

The last row is why the middle column's leaks are worth documenting but not
worth contorting the design over: an adversary who will log your request
patterns will also serve you a client that exfiltrates your key. On a
self-hosted deployment that adversary is you, which is the point.

## What the server knows anyway

- **How many records exist**, and how large each row is — to a size
  bucket, not a byte count. Every sealed payload is padded to a 512-byte
  floor and to Padmé above it
  ([ADR-0041](adr/0041-note-payloads-are-padded.md)), so two rows below the
  floor are one length whatever they hold, and a larger row's length says
  its size to within a handful of buckets. A small edit and a large one
  below the floor look the same; a checkbox tick has no length of its own.
  Padding hides a length and nothing else: when rows are written, and how
  many, stay in the sequence bullet below.
- **How large a picture is, to the byte.** A blob is a plaintext and a
  117-byte envelope, and it is not padded: what a record gets from
  ADR-0041 an attachment does not get, because Padmé on ten mebibytes
  would cost up to a megabyte of uplink, of `bytea` and of every device's
  disk for each picture, in both directions. So the length of a blob row
  is the length of the file, and a host that can guess which picture it
  is — one published elsewhere, or one it has seen on another account —
  confirms the guess by size alone. What it still cannot learn is which
  note holds it: the list lives inside the note's own payload
  ([ADR-0014](adr/0014-attachments-as-content-addressed-blobs.md)).
- **Whether a row is a checkpoint or a delta.** `kind` travels and is
  stored in plaintext beside the record id, because pull answers a record
  with its newest checkpoint and the deltas after it, and the push that
  stores a checkpoint compacts behind it
  ([ADR-0040](adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).
  It does not say what type a record is: every record is written as both.
- **The sequence**: the order writes happened in, and therefore how much
  activity there was between any two pulls.
- **Device liveness**: how many devices, when each last synced, and how far
  each has read ([ADR-0003](adr/0003-opaque-per-device-tokens.md)) — needed
  so tombstones can be collected.
- **That an account has key material**, and how large the wrapped keyring is.
  Since every account is encrypted, having it distinguishes nobody — an
  account without it is one nobody has enrolled since encryption existed.
  What the size does say is who has set a passphrase, because that adds a
  second wrap to the document; the choice leaks, not the passphrase. The
  Argon2id salt and cost parameters sit in the clear beside it deliberately,
  so they can be raised later without invalidating an existing wrap
  ([`encryption.md`](encryption.md)).

**No personal data at all.** There is no email, no password and no profile
([ADR-0019](adr/0019-api-keys-not-passwords.md)) — an account is a random id
holding opaque blobs. Even a device's name is a record rather than a column,
so "work laptop" is not something the server gets to read.

## What it deliberately does not know

- **Content** of any record.
- **What type** a record is. The type lives in a header inside the
  encrypted, padded payload ([ADR-0018](adr/0018-records-on-the-wire.md)),
  and there is one table, so a note, a label set and a settings blob are
  indistinguishable rows: each is a document whose rows are checkpoints
  and deltas alike.
- **How far behind a writer was.** A checkpoint push carries
  `pulled_through_seq`, the log position its writer had pulled through, so
  the push can compact the record's deltas at or below it. The push uses it
  and nothing stores it: a dump holds no per-row trace of how current each
  writer was, and a host logging requests learns nothing from it that the
  same device's pull cursor did not already tell it. A record's delete
  carries `applied_seq`, the newest row of that record its device had
  applied, so the server can refuse it over a newer one; it is compared
  and dropped the same way, stored and logged nowhere, and says less than
  the cursor the same device pulls with. Every sync call also names the
  highest position its device has heard (`Keepclone-Log-Seen`) and the
  identity of the log it reads, so a restore from an older backup is
  found; both are compared and dropped, and the one identity stored per
  account is random and says which log, not when or why it restarted
  ([ADR-0045](adr/0045-a-restored-log-is-found-by-its-identity.md)).
- **When a change was made.** No timestamp is stored on a log row at all
  ([ADR-0012](adr/0012-blind-append-only-log.md)) — a per-write timestamp is
  a precise activity timeline (working hours, sleep, timezone, holidays) and
  was the most sensitive non-content field in the schema. Ordering comes from
  the sequence, and client times travel inside the payload.
- **Which device wrote what.** The log carries no device id; echo
  suppression is the client's job.
- **How many labels an account has.** The labels record has a random
  per-account id and is referenced only from inside the encrypted settings
  payload, so it cannot be picked out from the notes around it.

## Known residuals

Stated plainly rather than defended against, because each is either cheap for
the adversary who matters or expensive to fix for little gain.

**The settings record may be identifiable.** Its id is derived
(`HKDF(id_key, "settings")`) so a dump alone does not reveal it — but an
observing host identifies it by watching which record every client fetches
first. The exposure is small: settings is a near-constant-size pointer
record that every account has.

That the dump reveals nothing rests on the derived id being **shaped like
every other record id**, which for a while it was not: the derivation
rendered its 16 bytes as bare hex while every other id was a v4 UUID, so
`where record_id not like '%-%'` picked the settings record out of any
account without observing a single request. The derivation now pins the
version and variant bits and formats as a v4 (`record_ids.dart`), which is
what the paragraph above has always assumed. Worth stating because the trap
generalises: a derived id is only unremarkable if it is **indistinguishable
in form** from the ids around it, not merely unpredictable in value.

Both sides now hold the client to that shape — a rejection at
`SnapshotQueue`, in every build mode rather than only where asserts run, and
a rejection on push at the server. Read as a **schema tripwire, not a
security control**: it is syntactic, so a client set on marking a record can
push a landmark constant that satisfies it exactly; and the only client able
to write to an account already holds that account's token. Over
`https://` that is one of the account's own devices; over plain `http://`
it can be anyone on the network, and marking a record is the least of
what they can do with it ("Over plain http://, the network is an
adversary", below). Nor can a client verify
the server ran the check at all. What it buys is that our own future bug
fails loudly instead of quietly marking a user's account. The property itself
is established client-side, where ids are generated, and holds there
regardless of what the server does.

**The derivation now runs off the account's own key.** It is
`HKDF(id_key, "settings")`, where `id_key` comes from the account's keyring
([ADR-0020](adr/0020-key-management.md)) — generated on the first device,
never sent to the server, and never rotated. Two accounts therefore compute
different settings record ids, which closes the gap this section used to
record: for a while the derivation ran off a named constant, so every account
computed the *same* id and anyone with the code could pick that row out of a
dump without observing a single request. The record is also not written at
account creation, which is what keeps it from being the account's lowest
surviving sequence and therefore obvious by position.

Deriving the id is therefore **defence in depth and a structural invariant**
— "no record id is special" stays true as the system grows, so no future
feature keys off a well-known landmark — rather than a defence against an
active host. If the settings payload ever grows into something size-revealing
(a pinned-label list, per-device config), the available mitigation is to
write decoy records at account creation. The one user-changeable setting
it carries — the snapshot cadence, one small integer — does not: the
record is still near-constant-size, and the field is absent on an account
that has never changed it. Note the trap: decoys can never be
purged, because whichever record survives a cleanup is the real one.

**Everything the payload knows about itself stays inside the ciphertext.**
A sealed row is a header — the record's type, its format generation and
compatibility bounds ([ADR-0026](adr/0026-payload-format-versioning.md)) —
followed by the document's bytes, whose own version vectors say which
change builds on which; fork provenance on a copy
([ADR-0027](adr/0027-fork-detection-and-resolution.md)) goes there too.
All of it is encrypted and padded. Outside the ciphertext any one of these
is a fingerprint — which app version wrote each record, which version
begat which, which notes are related — handed to the host row by row. The
server can act on none of them, so it carries none of them. The one thing
about a row it does carry in the clear, `kind`, it acts on.

**What the server does learn per request is the client's API version**, a
`Keepclone-Api-Version` header ([ADR-0029](adr/0029-api-version-negotiation.md))
it needs in order to refuse clients below its floor. Coarse — roughly what
the TLS stack and request shape already give away — and accepted. The
payload format generation is deliberately *not* in the header; the two
version numbers move independently so that the one the server enforces
reveals nothing about the one it must not see.

**Traffic analysis is not addressed.** Request timing, sizes and ordering
reveal usage patterns. Fetching a target record inside a batch of random ids
would blunt it; not built, and not worth it while the same adversary can
serve modified code.

**Deleting a label for good removes its name.** Purging a label replaces
its entry by a bare `purged` marker, so notes referencing the id still
resolve ([ADR-0018](adr/0018-records-on-the-wire.md)), and takes it off
every note. The write also cuts the record's history: the checkpoint that
follows carries the labels record's state and nothing behind it, its push
deletes every older checkpoint and the deltas that checkpoint holds, and
each device rebuilds its own copy from it
([`architecture/history.md`](architecture/history.md)). Renaming a label,
and renaming a device, cut the same way, and so do a label's trash, its
restore and a create that brings it back, which remove no name. Removal
is not instantaneous: a rename written on a device that had not seen the
purge puts a *new* name on the server in that device's own cut, when the
cut reaches the server before the purge does (an exit flush sends no cut
and holds the rename back for the next pass), and that name leaves at the
next sync in which some device sees both and writes the purge back —
itself a write that removes a name, so itself a cut. One sync round, not
forever. A host
logging requests sees a checkpoint push marked `cuts_history` — that some
record dropped its history, never which record or what it said, nor
whether a name left with it, since a trash or a restore cuts too; a dump
sees nothing, because the flag is used by the push and stored nowhere.

**A device writes under one peer id, and it is a durable pseudonym.**
Every CRDT operation carries the peer id of the device that made it. That
id is a random value the device mints once, when the account first opens on
it, and keeps only in its own local database: it is never synced, never
written into a record, and cannot be computed from anything that leaves the
device — not from the keyring, not from the device id the devices record
names, not from the token. The row it is kept in names the account it was
minted for, and an account that finds another account's row there mints a
fresh peer rather than adopting it, so a device enrolled in two accounts
writes under two unrelated values and nothing correlates them. The server
never sees the value either: it is inside the ciphertext
([ADR-0001](adr/0001-server-never-reads-note-content.md)), so a server
breach does not expose it. It bites in one place: an attacker holding both
the account's keys and the data reads how many devices the account has ever
written from and which records each of them touched. Read the missing link
as a **cost, not a defence** — it removes the trivial, computable
attribution and nothing more. Evidence from outside the account still names
a peer. The peer set is readable from the data, so **elimination** works:
an attacker holding the user's devices reads the link off each one, and a
peer none of them claims belongs to the one device left — a device whose
app data was deleted most clearly of all, since wiping it is exactly what
leaves its peer without a link to read. So does **pattern**: a peer that
only ever edits one kind of note, that writes only in working hours, or
that stops on the day a device was replaced identifies its writer with no
identifier at all. Those are instances rather than a list; a backup,
another service or knowing the person do the same. That class is not
addressed here and is not meant to be: it is already inside the risk a user
takes on by keeping and syncing notes digitally at all. **Removing a device
does not take that back.** Its entries stay in every record's version
vector, and neither an account record's cut nor a note's horizon compaction
drops a peer ([`architecture/history.md`](architecture/history.md)) — so
there is no sync round and no waiting period after which the traces are
gone, and no screen may imply one. The only complete escape is manual:
export the notes, delete the account, wipe the devices, and re-import into
a fresh account. The trade is deliberate: the alternative is a fresh peer
on every edit session, which grows every record without bound and is never
reclaimed.

**Registration is open by default** ([ADR-0004](adr/0004-registration-is-open.md)).
Anyone who can reach the API can create an account unless the operator sets
`keepclone.account.registration.open` to false. The deployment target is a
private network where reachability is the gate; a public deployment should
close it.

## Authentication

Two secrets, deliberately unrelated
([ADR-0019](adr/0019-api-keys-not-passwords.md)). An **API key** enrols a
device; a **per-device token** authenticates every request thereafter. Both are
256 random bits stored as a SHA-256 hash, so a database dump cannot be replayed
as either. SHA-256 rather than a slow KDF because the input is full-entropy
random output — there is no guessable secret left in the auth path.

The API key is transmitted to the server at every enrolment, so it can never be
encryption key material. The client discards it once enrolled, keeping only the
token, so a stolen unlocked device yields one revocable credential rather than
the account's.

Revocation is real: deleting the device row signs it out immediately, and the
user can do it from any other device. A device inactive past a threshold is
signed out automatically — which is also load-bearing for garbage collection,
since a device that never returns would otherwise pin every tombstone on the
account.

The token and the unwrapped keyring both live in the platform keychain
([ADR-0008](adr/0008-auth-token-in-secure-storage.md)), not in the local
database, and in separate entries: a revocation drops the session and keeps
the keyring, because the unsynced notes on the device can only be read with
it.

A third entry holds the server's address, a copy of what the local database
holds. It is no secret and opens nothing — anyone who can read the database
reads the same address — and it is there to outlive the database: a phone
whose notes will not open starts over with a new one, bound to the account
from the kept keyring and this address, so nothing has to be typed
([`recovery.md`](recovery.md#keepclone-could-not-open-its-notes-on-this-phone)).
A sign-out removes it with the two keys.

Separate entries are also what a **locked app that goes on syncing** needs,
since storing ciphertext needs no keyring. That gate is not built. What used
to stand in its way is gone, though: a device that skipped what it could not
read advanced its cursor permanently past it, and such records are now held
and retried instead
([ADR-0024](adr/0024-unapplicable-records-are-quarantined.md)).

## Over plain http://, the network is an adversary

The three adversaries above are the server's host. A device that talks
to its server over plain `http://` adds a fourth: anyone on a network
between the phone and the server — the same Wi-Fi, the same LAN, any
hop across the internet. Android's cleartext policy does not stop it.
The core opens its own sockets
([ADR-0042](adr/0042-the-phones-tls-is-rustls-on-ring.md)), and the
picture upload job, which sends with the platform's own HTTP stack
after the person leaves the app, runs under a network security config
that allows cleartext for the whole app (RFC028): a config is built
into the APK and cannot follow an address typed later. The core stays
the gate: the job sends only to the address the core put in its order.

Note content stays sealed on the wire as at rest
([ADR-0001](adr/0001-server-never-reads-note-content.md)). What crosses
in the clear is what lets someone act as the account:

| | A listener on an `http://` link |
|---|---|
| Reads the device token | **Yes**, on every request, every few seconds |
| Reads the API key | **Yes**, at every join and in the answer that creates an account |
| Reads the account id, the wrapped keyring and the request metadata | **Yes** |
| Deletes every note on every device, for good | **Yes**, with the token or the key: a purge of every record |
| Signs every device out, revokes keys, mints a key for itself | **Yes** |
| Stops the recovery code from joining a new device | **Yes**, by replacing the wrapped keyring |
| Withholds, rolls back or reorders rows | **Yes**, by changing traffic |
| Reads a note | **No** — unless the passphrase is weak |
| Changes a record unnoticed | **No**: the record id is bound into the seal |
| Learns the recovery code or the passphrase from the wire | **No** |

**A weak passphrase can be guessed offline.** A token fetches the
wrapped keyring, and the passphrase wrap is guessable
([`encryption.md`](encryption.md)); with the passphrase, every note can
be read. The recovery-code wrap is full-entropy and cannot be guessed.
So "cannot read a note" holds for a long passphrase, or for none.

One more is inferred from `enrolment.rs` and not tested: at a join, a
listener who changes traffic can answer that the account has no keys.

Over `https://` none of this happens: the request stops at the
handshake, before the token is sent.

**The rule is the person's informed choice**
([ADR-0044](adr/0044-a-plain-http-server-needs-the-persons-consent.md)).
`https://` joins with no warning. `http://` joins, for any address,
only once the person has ticked a box beside a warning that says
someone on the network could delete every note on every device. The
core refuses to send a credential to an `http://` address without that
confirmation, and follows no redirect at all, so none from `https://`
to `http://`. The picture upload job carries the device token too, and
follows no redirect either: it refuses every one itself and hands the
3xx back to the core, which reads it as a failed upload. The connect
screen asks: every control that sends a
credential waits for the box, and the tick crosses with the command
(`mobile/doc/architecture/auth.md`).

Two costs are accepted with it:

- **Roaming.** A phone with `http://192.168.1.10` saved, carried to a
  café, office or hotel network that uses the same range, sends its
  token to whatever machine answers at that address there.
- **The same LAN.** Anyone on the server's own network reads the token
  and the key, whatever the address looks like.

Past the connect screen nothing reminds the person that the link is
unencrypted.

## A CA installed on the phone

The core trusts a certificate that chains to a CA in the phone's user
trust store, not only the system's
([ADR-0042](adr/0042-the-phones-tls-is-rustls-on-ring.md)). That is
what lets a self-hoster's own CA work without the person configuring
the app. The picture upload job trusts the same: its platform HTTP
stack reads the app's network security config, which declares the
system and the user store, so a picture reaches the server the core
reaches. The cost: whoever gets a CA installed on the phone — an
employer's device management, or someone holding the phone unlocked —
and sits between it and the server can open the `https://` connection.
They then read and do what a listener on an `http://` link can, in the
table above. Note content stays sealed.

## On the device

The threat model above is about the server. Users reasonably ask a different
question — *is my laptop safe?* — and the honest answer differs by platform.

Every device holds a full, readable replica, because an offline-first notes app
has to. So a running, unlocked device gives up its notes the way it gives up
email, and nothing in the key hierarchy changes that. Per-note locking, if it
is ever built, is a shoulder-surfing feature and not a defence.

What protects the local database today is the platform, and only that:

- **Android** — per-app UID isolation plus file-based encryption tied to the
  lock-screen credential. Reasonable on a screen-locked, non-rooted device.
- **Linux desktop** — essentially nothing. A file under the user's home
  directory, readable by any process running as that user, encrypted only if
  they chose full-disk encryption.
- **Web** — browser storage in the origin, which the hostile-host row above
  already calls fatal. Supported on those terms and best-effort by
  construction ([ADR-0037](adr/0037-web-is-a-supported-target.md)).
  A cold load asks no other host: the app, CanvasKit and Roboto all come
  from the origin that served the page. What can still leave is the
  engine's glyph fallback — a code point the bundled face does not carry,
  emoji and non-Latin scripts among them but `→` and `☑` too, is fetched
  from Google's font host when it is first drawn, and that host then
  learns a client address and when it loaded. Latin text draws without
  it.

**The intent is SQLCipher**, keyed from the platform keychain, on the platforms
that support it. The argument is coherence rather than the stolen phone: it
would be incoherent to encrypt notes so the server cannot read them and then
leave them in a plaintext file in a laptop dotfile. What it closes is file
extraction — backups, a stolen machine without full-disk encryption, a rooted
phone, a shared login. Not built.

One constraint for whoever builds it: **the database key must not be
biometric-gated.** The gate belongs on the keyring alone. A locked app still
pulls — storing ciphertext needs no keyring, only somewhere to put it — and a
database it cannot write is a device that cannot sync while locked at all.

The keyring's own gate has two forms, and
[ADR-0021](adr/0021-foreground-sync-and-best-effort-delivery.md) explains why
the choice is not free: gating it in the app protects against someone holding
your unlocked phone, while gating the keychain entry itself is stronger and
permanently rules out any unattended push, since sealing needs the key.

**A picture on its way up is a sealed copy, and never backed up.** On
Android the core writes each picture it hands to the upload job as a
file of its sealed bytes under the app's no-backup directory, which
Android never copies into a backup or to another device. The core
removes each file once its answer is read or its order cancelled, and
every one at sign-out. The device token the upload needs rides in the
order in memory and is written nowhere but the keychain entry the core
already keeps (ADR-0008).

**Remote wipe is not something this design can offer.** Revoking a device stops
future sync; it cannot reach back and erase what is already there, because an
attacker doing forensics never runs our code. That is also why a device signed
out remotely keeps its local data — deleting it would destroy unsynced work in
the legitimate case while achieving nothing in the hostile one.

**The log a person shares carries no content.** The phone keeps a log
the person reads and shares from Settings → App log, to report a
problem to whoever runs their server — the maintainer, an operator,
anyone. It leaves the phone only when they share it, as a text file
through Android's share sheet, and it is written on the assumption that
it reaches a stranger. A line carries times, levels, status codes,
error kinds, the core's error messages, counts, record ids and blob
hashes — which the server stores anyway. It never carries note text, a
title, a checklist item, a label or device name, the server's address,
the account id, key material, the passphrase, the recovery phrase or
the device token. The core's lines are held to that by a test over an
account holding marked content; the shell's by the rule in
`mobile/CLAUDE.md` ("Logging"). An error's message can quote SQLite or
the document library, which is the residual: none of the faults the
test drives quotes content
(`mobile/doc/architecture/log.md`, "What a line may carry").

## Still to build

- **Encryption at rest on the device**, per the section above.
- **Integrity.** Nothing currently detects a host that withholds or rolls
  back records on purpose. An honest operator's restore from an older
  backup is found — a device's position above the log's end makes the
  server give the log a new identity, and every device reads it again
  ([ADR-0045](adr/0045-a-restored-log-is-found-by-its-identity.md)) — but
  a host that lies can answer the old identity and a log that fits it.
  Signing the sequence, or a hash chain over it, is the known direction.
- **Recovery from an exposed keyring.** The format keeps epochs so rotation
  stays possible, but nothing re-encrypts an account, and rotation cannot
  un-expose what is already stored: anyone holding the old keys and a copy of
  the ciphertext keeps those notes permanently
  ([`encryption.md`](encryption.md)).
- **A decrypting replica**, which is now the sanctioned way to get readable
  data server-side ([ADR-0005](adr/0005-end-to-end-encryption-is-always-on.md))
  rather than an escape hatch in the app. It holds the account's keys, making
  that host as sensitive as a phone.

## For people running this

- Put it behind a VPN or a private network. The design assumes reachability
  is a gate.
- Your Postgres holds ciphertext. A dump is not a set of readable notes, and
  nothing you can run turns it into one.
- **Back up `account_key_material` with the log, and restore them together.**
  It is one row per account and cannot be regenerated from anything the
  server holds — a recovery code unwraps the keyring, it does not recreate
  it. An account restored without its key material has records nobody new can
  read.

  **The app can put it back, from a device that was enrolled before the
  loss.** That device still holds the keyring and rebuilds the row from it,
  needing no secret from the user; it is offered on the notes list and on the
  account screen ([`doc/recovery.md`](recovery.md)). The account comes back
  with its recovery wrap alone, so any passphrase has to be set again.

  **Adoption is refused on such an account**, so a device that holds no keys
  cannot quietly replace them with fresh ones: `POST /account/key-material`
  answers `409 account_has_records` once an account has written, decided from
  `accounts.last_seq` and never by reading a record. That closes the way this
  used to end — the next device to enrol adopting the account and stranding
  everything written before the restore — but it is a repair and not a
  backup: if no enrolled device survives, the records stay sealed for good.
- **Restoring the whole database from a backup is supported.** The devices
  still signed in find it on their next sync and send back every note they
  hold, the ones written after the backup included
  ([`doc/recovery.md`](recovery.md#what-if-i-lose-the-server),
  [ADR-0045](adr/0045-a-restored-log-is-found-by-its-identity.md)). A device
  enrolled after the backup is signed out and enrols again; a note deleted
  for good after the backup comes back once; pictures added after it stay
  lost. `backend/README.md` has the steps.
- Tell anyone you host for that you *cannot* read their notes, and that this
  cuts both ways: there is no escrow and no support path that recovers an
  account ([ADR-0020](adr/0020-key-management.md)). Their recovery kit is the
  whole of the safety net.
