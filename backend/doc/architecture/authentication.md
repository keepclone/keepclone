# Authentication

Two secrets, deliberately unrelated
([ADR-0019](../../../doc/adr/0019-api-keys-not-passwords.md)). An **API key**
enrols a device; an **opaque per-device bearer token** — not a JWT
([ADR-0003](../../../doc/adr/0003-opaque-per-device-tokens.md)) — authenticates
every request after that.

There is no email and no password. An account is a random id owning opaque
blobs, which keeps personal data out of a server whose whole premise is that
it cannot read anything.

At enrolment the server generates 256 random bits, stores their SHA-256 on the
device row, and returns the token once. The client keeps it in the platform
keychain (`flutter_secure_storage`) and sends it on every call, and **discards
the API key** — so a stolen unlocked device yields one revocable token rather
than the account's credential.

- **No expiry, no refresh flow.** A notes app should not ask you to sign in
  again, and a never-expiring token is the honest way to say that.
- **Revocation is real.** Deleting a device row signs it out immediately. A
  stateless JWT cannot do that without a blocklist, which gives back the
  statelessness it was chosen for.
- **Hashing is SHA-256, not BCrypt**, because the input is full-entropy
  random output — a slow KDF would only tax every request without making a
  2^256 search meaningfully harder. Keys and tokens are the same kind of
  object and share one implementation, `OpaqueSecrets`. With no guessable
  secret left in the auth path, there is nothing for a timing-parity decoy to
  protect either.
- **Keys and devices are separate lists.** Revoking a key stops future
  enrolments; it deliberately does not sign out the devices that key already
  enrolled, or rotating one would become a mass logout. Each device records
  which key let it in.

Cost: one indexed lookup per request. At this scale, irrelevant; in exchange
the whole refresh-token apparatus never has to be built. This mirrors how
Immich handles the same problem.

**`last_seen_at` is written when a request authenticates**, not when it
syncs, throttled by `keepclone.auth.device.last-seen-refresh-interval` (5
minutes) because the client polls every five seconds and nothing reads
liveness at that resolution. So it means "this device called the server",
which is what the inactivity sign-out should be measuring.

**Signing out is not purely a security action.** A device that never reports
back would pin every tombstone on its account forever, so `auth/` signs out
anything silent past `keepclone.auth.device.inactive-after` (90 days) on its
own daily schedule, `keepclone.auth.device.sign-out-cron` (03:30), half an
hour before sync's `keepclone.sync.maintenance-cron` (04:00). The two used to
run inline, in that order, and no longer have to: sync notices the device is
gone on whichever pass comes next, and a late sign-out costs one more pass.
Ninety days is therefore also the ceiling on how long a deleted note's
tombstone can survive
([ADR-0003](../../../doc/adr/0003-opaque-per-device-tokens.md),
[`tombstone-collection.md`](tombstone-collection.md)).

Registration is open **by default**, because the deployment target is a
private network where reachability is the real gate
([ADR-0004](../../../doc/adr/0004-registration-is-open.md)). Set
`keepclone.account.registration.open: false` for anything publicly reachable and hand
out keys yourself; the unauthenticated `GET /server/info` tells the client
which mode it is talking to, which it needs anyway to confirm an address
before anyone pastes a secret into it.

**Device names are not stored here.** A name like "work laptop" is personal
data, so it lives in the account's encrypted `devices` record and the devices
list is assembled client-side: the server supplies identity, last-seen and
which row is the caller, the record supplies names.
