# Security model

What this system protects, from whom, and — more usefully — what it does
not. Decisions behind it live in [`doc/adr/`](adr/README.md); this describes
the resulting posture in one place.

> **Status.** The envelope and the blind server are built. Key management is
> not ([ADR-0005](adr/0005-opt-in-end-to-end-encryption.md)): today every
> payload travels as `{"v":1,"enc":"none","data":…}`, which is plaintext in a
> wrapper. Everything below describes the posture *with encryption enabled*,
> and says so where the current state differs.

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
| Count records, see their sizes | Yes | Yes | Yes |
| Withhold, roll back or reorder records | No | No | **Yes** |
| Serve modified client code (web) | No | No | **Yes — fatal** |

The last row is why the middle column's leaks are worth documenting but not
worth contorting the design over: an adversary who will log your request
patterns will also serve you a client that exfiltrates your key. On a
self-hosted deployment that adversary is you, which is the point.

## What the server knows even when everything is encrypted

- **How many records exist**, and how large each one is.
- **The sequence**: the order writes happened in, and therefore how much
  activity there was between any two pulls.
- **Device liveness**: how many devices, when each last synced, and how far
  each has read ([ADR-0003](adr/0003-opaque-per-device-tokens.md)) — needed
  so tombstones can be collected.
- **Account email**, for login.

## What it deliberately does not know

- **Content** of any record.
- **What kind** a record is. The kind lives inside the encrypted payload
  ([ADR-0018](adr/0018-records-on-the-wire.md)), and there is one table, so a
  note, a label set and a settings blob are indistinguishable rows.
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
(`HKDF(master_key, "settings")`) so a dump alone does not reveal it — but an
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

Both sides now hold the client to that shape — an assert at `SnapshotQueue`,
and a rejection on push at the server. Read as a **schema tripwire, not a
security control**: it is syntactic, so a client set on marking a record can
push a landmark constant that satisfies it exactly; and the only client able
to write to an account already holds that account's token, which is an
adversary this model does not otherwise entertain. Nor can a client verify
the server ran the check at all. What it buys is that our own future bug
fails loudly instead of quietly marking a user's account. The property itself
is established client-side, where ids are generated, and holds there
regardless of what the server does.

**Until key management lands, that derivation offers no confidentiality at
all.** There is no master key yet ([ADR-0005](adr/0005-opt-in-end-to-end-encryption.md)),
so the client derives from a named constant and **every account computes the
same settings record id**. Anyone with the code can pick that row out of a
dump. It is not a leak the design accepts permanently — the derivation is
implemented and only its key input is a placeholder — but it is true today,
and it stays true until keys exist. The record is not written at account
creation, which is what keeps it from also being the account's lowest
surviving sequence.

Deriving the id is therefore **defence in depth and a structural invariant**
— "no record id is special" stays true as the system grows, so no future
feature keys off a well-known landmark — rather than a defence against an
active host. If the settings payload ever grows into something size-revealing
(a pinned-label list, per-device config), the available mitigation is to
write decoy records at account creation. Note the trap: decoys can never be
purged, because whichever record survives a cleanup is the real one.

**Traffic analysis is not addressed.** Request timing, sizes and ordering
reveal usage patterns. Fetching a target record inside a batch of random ids
would blunt it; not built, and not worth it while the same adversary can
serve modified code.

**A deleted label leaves a marker.** Purging a label removes its name from
the server, from every device and from history, but keeps a bare id so that
notes referencing it still resolve ([ADR-0018](adr/0018-records-on-the-wire.md)).
What remains is an opaque identifier meaning "something was here".

**Registration is open** ([ADR-0004](adr/0004-registration-is-open.md)).
Anyone who can reach the API can create an account. The deployment target is
a private network where reachability is the gate; a public deployment must
disable it.

## Authentication

Opaque per-device bearer tokens, never expiring
([ADR-0003](adr/0003-opaque-per-device-tokens.md)). The server stores a
SHA-256 of the token, so a database dump cannot be replayed as a login.
SHA-256 rather than a slow KDF because the input is full-entropy random
output; passwords, which are guessable, use BCrypt.

Revocation is real: deleting the device row signs it out immediately. A
device inactive past a threshold is signed out automatically — which is also
load-bearing for garbage collection, since a device that never returns would
otherwise pin every tombstone on the account.

The token lives in the platform keychain
([ADR-0008](adr/0008-auth-token-in-secure-storage.md)), not in the local
database.

## Still to build

- **Key management** — a random master key wrapped by a passphrase-derived
  key, a recovery code, distribution to new devices, and the re-upload
  migration for existing records. Until this lands, `enc: "none"` means the
  server *can* read content; the design simply never does.
- **Integrity.** Nothing currently detects a host that withholds or rolls
  back records. Signing the sequence, or a hash chain over it, is the known
  direction.
- **A decrypting replica**, if direct SQL over plaintext is ever wanted. It
  would hold the master key, making that host as sensitive as a phone.

## For people running this

- Put it behind a VPN or a private network. The design assumes reachability
  is a gate.
- With `enc: "none"`, your Postgres holds readable notes. Back it up
  accordingly.
- If you host for other people, understand that until key management ships
  you can read their notes, and they should be told so.
