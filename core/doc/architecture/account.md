# The account's lifecycle

Everything between a server address and an open account, and back out
again. It is the core's, not a shell's: a shell that had to do this
itself would have to speak HTTP and hold key material, which are the two
things the architecture keeps out of a shell (ADR-0038).

```text
src/ports.rs        SecureStore: three named entries a shell fills
src/device.rs       what this device knows about itself, in `meta`
src/secret.rs       SecretString: a credential or key material as a
                    string nothing prints
src/api.rs          the account and auth endpoints over the Http port
src/enrolment.rs    Enrolment<H, S>: the commands before an account
src/account/keys.rs      the passphrase and the recovery kit
src/account/devices.rs   the account's devices and its API keys
```

The specification is [`doc/encryption.md`](../../doc/encryption.md) and
[`doc/recovery.md`](../../doc/recovery.md) at the repository root; the
endpoints are
[`backend/doc/architecture/api.md`](../../backend/doc/architecture/api.md).
This page says how the core implements them and what a reader has to
know to change it.

## Where the things a device holds live

```yaml
SecureStore, device_token:   the session. Revoked by the server, cleared
                             by a sign-out, and nothing else.
SecureStore, keyring:        every key the account has, as the JSON
                             document `unlock` returns. It opens records
                             and authorizes nothing.
SecureStore, server_base_url: a copy of the `meta` row below, written by
                             an enrolment and cleared by a sign-out. It
                             opens and authorizes nothing; it is here to
                             outlive the database, for a start over, and
                             nothing else reads it.
meta, device_id:             a v4 UUID minted once for the account this
                             database holds, and dropped with the rest of
                             it — so no server finds one id on two
                             accounts and reads them as one person.
meta, account_settings_id:   the settings record id derived from the
                             account's `id_key` — what tells a rejoin
                             from a move to another account, and a name
                             no server can read.
meta, server_base_url:       where this device syncs.
```

**The two secrets are separate entries because they are lost on
different occasions** (ADR-0008, ADR-0020). A revocation drops the
session and keeps the keyring, because the unsynced notes on the device
can only be read with it; a sign-out clears both. One entry holding the
pair would make the first take the second with it.

**Nothing in `meta` opens anything.** Every row describes this device on
one account, which is why a sign-out can empty the database whole, and
why the rows are not in the secret store: a keychain read may need the
user present, and none of these facts is worth waking them for. The
server's address has a copy there all the same, read by a start over
alone: it is the one row a database bound again from the kept keyring
cannot be given otherwise, and the person may not know it.

```text
src/ports.rs  SERVER_BASE_URL_ENTRY   the copy; bind writes it before
                                      the token, sign_out removes it
                                      after the token, the server's
                                      drop leaves it with the keyring
```

## A secret is a type here, and a plain field across the binding

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/secret.rs
    - core/crates/keepclone-core/src/api.rs
    - core/crates/keepclone-core/src/account/keys.rs
    - core/crates/keepclone-core/src/account/devices.rs
```

The device token, an API key and the recovery code are `SecretString`:
its `Debug` prints `SecretString(redacted)` and its bytes are wiped when
it drops, so `RecoveryKit`, `CreatedAccount` and `MintedApiKey` can
derive `Debug` and still be safe to print, and `reveal()` marks every
place that needs the string itself. `ServerConfig` writes its `Debug` by
hand for the same reason.

**The application API carries the same type, for the same reason.**
Every secret-bearing field of a `Command` or a `Reply` is a
`SecretString`, so the vocabulary is safe to print wherever it is
printed — which is what makes a `{:?}` written later harmless rather
than a leak waiting to be reviewed. It is the one thing the type gains
there: a hand-written `Serialize` beside its hand-written
`Deserialize`, because a secret has to cross the wire to be useful. That
crossing is the only place a secret deliberately becomes bytes on the
way out, and `Debug` still redacts on both sides of it.

**A binding hands that guarantee back.** `flutter_rust_bridge` generates
a Dart class per struct with a `toString()` that prints every field, and
`wasm-bindgen` a getter per field; a `SecretString` arrives in Dart as
the `String` it wraps, with no `Debug` and no drop to wipe it. The task
that bridges these types owns three things the core cannot do for it:
the generated class must not print these fields (a hand-written
`toString`, or a Dart wrapper type), the shell must not log the object,
and a screen showing the recovery kit must not leave it in a widget that
outlives the dialog. **The debt is the same for the vocabulary**: the
generated `Command` and `Reply` classes carry the same fields, and a
`toString` on either is a whole passphrase in a log line.

The other end of it is the store's own message.
`SecureStoreError::Unavailable` and `Refused` carry the platform's text
verbatim, and it reaches a shell as `Failure::SecureStoreUnavailable` or
`SecureStoreRefused`. **A shell filling this port must not put a value
it was asked to store into that message** — the core cannot strip what
it never saw, and what goes in there is on its way to a bug report.

## The ladder an enrolment climbs

```text
SD  Enrolment::enrol(base_url, api_key, secret, plain_http_confirmed)

  device            core                         server
    │ enrol(key, secret, confirmed)                 │
    │────────────────>│ not https://, unconfirmed:  │
    │<── refused ─────┤ PlainHttpNotConfirmed       │
    │                 │ POST /auth/enrol            │
    │                 │────────────────────────────>│  401 → InvalidApiKey
    │                 │<───────────── token         │
    │                 │ GET /account/key-material   │
    │                 │────────────────────────────>│
    │                 │<──── 200 material │ 404 no_key_material
    │                 │                             │
    │      200 ───────┤ unlock(material, secret)    │  fails → WrongSecret
    │                 │                             │  none  → SecretRequired
    │                 │                             │
    │      404 ───────┤ vault::create()             │
    │                 │ POST /account/key-material  │
    │                 │────────────────────────────>│  204   → adopted
    │                 │                             │  409 account_has_records
    │                 │                             │        → AccountHasRecords
    │                 │                             │  409 key_material_exists
    │                 │ GET /account/key-material   │        ↓
    │                 │────────────────────────────>│
    │                 │ unlock with the generated   │
    │                 │ keyring's own recovery code │  opens → it was ours
    │                 │ then with the user's secret │  else  → the winner's
    │                 │                             │  none  → KeysSetBy…
    │<── Enrolled ────┤ bind: the keyring, the      │
    │                 │ database, then the token    │
```

## A credential goes to an address that is not `https://` only once confirmed

ADR-0044's rule is the core's, so every shell gets it. The three
commands that send or receive a credential take the person's
confirmation, `plain_http_confirmed`:

```yaml
CreateAccount:        receives the account's first API key
Enrol:                sends the API key
RestoreKeysAndEnrol:  sends the API key
```

Without the confirmation, each of them refuses an address the core does
not read as `https://` with `Failure::PlainHttpNotConfirmed`
(`EnrolmentError::PlainHttpNotConfirmed` underneath). The check is the
first thing `Enrolment::enrol`, `Enrolment::restore_keys` and
`create_account_over` do: before the device id is minted, before the
secret store is read, before any request. So a refusal sends nothing and
changes nothing on the device. An `https://` address needs no
confirmation. `ServerInfo` sends no credential and takes none, so Test
connection works on an `http://` address before anything is confirmed.

**It fails closed.** Text that is not a usable address is refused like
`http://`, because the request URL is the base URL with a path joined
to it, and `http:` joined to `/auth/enrol` is `http://auth/enrol`.

**`Command::AddressVerdict` says how the core reads typed text**, in
every phase, and sends nothing. It is `server_address::verdict_on`, the
same reading the gate makes, so a screen that sends the address the
verdict was on, and asks for the confirmation whenever the answer is
not `Https`, never meets the refusal:

```yaml
Empty:     nothing typed, or only whitespace
Unusable:  does not parse, a scheme other than http or https, or no host
Https:     an https:// address; nothing to confirm
Http:      an http:// address; a credential needs the confirmation
```

It reads with the `url` crate, the parser reqwest builds every request
with, so text is judged the way it is sent: whitespace around it is
ignored, `HTTP://` is `http://`, and `http:host` is `http://host/`.

**A name typed with no scheme completes to `https://`.**
`notes.example.com`, `nas.lan:8080`, `192.168.1.10:8080/keep` and
`[fd00::1]:8080` answer `Https` with `completed_address` set to
`https://` and the text as `url` reads it: trimmed, with any tab or
line break inside it dropped (`server_address::completion_of`); the
screen shows that address and sends it from then on (ADR-0044). Text
with a scheme of its own, text holding `//` (`http//notes.test`), and
text that would not complete to an `https://` address
(`notes example.com`) get no completion and the verdict on themselves.

**The gate does not complete.** `CreateAccount`, `Enrol` and
`RestoreKeysAndEnrol` read their base URL through `verdict_on` alone, so
a bare name sent as one is `Unusable` and refused without the
confirmation. A shell that ignored the completion would otherwise send a
key to an address the person never saw.

**Nothing keeps the confirmation.** It covers the join it came with; the
saved base URL's scheme says afterwards whether the link is encrypted,
and the account's own requests to the saved address ask nothing. The
client follows no redirect, so a typed `https://` stays `https://`
(`sync.md`, "reqwest follows a redirect from `https://` to `http://`
unless told not to").

### `url` reads `nas.lan:8080` as a scheme, not a host and port

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/server_address.rs
```

`Url::parse("nas.lan:8080")` succeeds with the scheme `nas.lan` and no
host; `localhost:8080` the same. Asking the parser "has this text a
scheme?" therefore refuses every host-and-port a person types.
`completion_of` reads a scheme the way `url` does, with one exception:
`<name>:<digits>` up to the path is a host and port. `http` and
`https` are always a scheme, so `http:8080` stays the `http://` address
`url` sends it as. Tabs and line breaks are dropped before the reading,
as `url` drops them: `ht\ttp:8080` is `http:8080`.

## The keyring is in the keychain before the server hears of it

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/enrolment.rs
```

The ladder writes in four places — the `device_id` row, the secret
store, the account's tables and the secret store again — and the order
is not the order the calls read in. Two things must hold at every point
one of them can fail, and neither is true of the obvious order:

```yaml
no stranded account: the server never holds key material whose keyring
                     no device has. A freshly generated keyring is the
                     only irreplaceable one — its recovery code exists
                     nowhere else and nobody has written it down yet —
                     so it is in the keychain before the material built
                     from it is uploaded. A keyring being replaced is
                     not irreplaceable: its own server holds material
                     the user's recovery code still opens.
no mismatched pair:  the store never holds a token and a keyring of two
                     different accounts. The token is removed before the
                     keyring entry is written and written again only
                     once the keyring beside it is the account's, so the
                     worst a failure leaves is keys with no session.
```

What each failure point leaves, and what a retry does with it:

```yaml
the keyring write:    nothing uploaded, nothing bound, no token.
                      Enrolling again adopts with a new keyring.
the upload, no answer: the keyring stays held. The material may or may
                      not be stored; enrolling again finds out — the
                      held keyring opens what was stored, and adopts
                      again where nothing was.
the upload, refused:   the server took nothing, so the store goes back
                      to the keyring and token it held.
the database:          the keyring is the new account's, there is no
                      token, and `open_account` says NotEnrolled.
                      Enrolling again binds the tables and finishes.
the token write:       the same, one step further on.
```

**The ladder tries the keyring this device already holds before it asks
for a secret.** That is what makes every "enrol again" above converge: a
device whose adoption landed has no secret to type, because the recovery
code it would type is inside the keyring it is holding.

`doc/encryption.md`'s "leaving no session behind" is about the token: a
refusal leaves no session, and a keyring with no session opens records
on this device and authorizes nothing.

**The generated keyring is tried against the winner's material first.**
Its recovery code opens exactly one document: the one this device
uploaded itself. So an upload that landed and whose answer was lost
costs nothing — the material coming back is its own — and a device that
genuinely lost the race falls through to the secret the user typed.

**A first adoption is never replaced.** The server refuses a second one,
and this code never sends one: overwriting the winner's material would
strand every record the winner has already sealed.

## What a rejoin keeps, and what a move clears

`bind` compares the account's derived settings id with the row this
database carries.

```yaml
same account:      the tables stay. The pull position goes back to zero,
                   a signed-out state is forgotten and every note the
                   account had, or may have had, is marked
                   (`keepclone_sync::rejoin`), so the log is read again
                   from the start and what it never names is found
                   deleted.
another account:   `clear_account_data` drops every table, `meta` with
                   them, and builds the schema again. Nothing is put
                   back, the device id included.
no row yet:        the same clear, over whatever an interrupted
                   enrolment left — a database with no fingerprint is
                   not this account's — and then the device id this
                   enrolment presented, minted for it a moment earlier
                   and already on the account's list, written back.
```

**The id this enrolment sent is still the one the new account lists.**
Which account it is can only be read off the keyring, and the keyring
needs the session that `POST /auth/enrol` returns, so `bind` learns of
the move after the id has gone out. What the clear settles is the
enrolment after it: that one draws a fresh id, and the account it left
and the account it joined hold no id in common from then on. A shell
that offers a sign-out before a second account is what keeps even the
first one apart.

**The rejoin marks; the engine's pull settles.** A row the device has
already applied merges into the same state (ADR-0040), and the horizon,
fork and tombstone machinery answers every record the re-read names.
What it cannot answer is a note the account deleted for good while the
device was away, whose tombstone was collected meanwhile: no row names
it. So the rejoin marks every note the account had, in the transaction
that puts the cursor back — one the server is known to have stored, and
one made here whose push went out with no answer and no ack since,
since the server may have stored that too and can no longer tell a
replay of it from a first push; each page clears the marks of what it
names;
the pull that drains ends each note still marked as its tombstone would
have, an owed edit kept as a copy; and nothing is pushed until then
([`sync.md`](sync.md#a-rejoin-finds-a-purge-by-absence-and-only-once-the-re-read-drains)).
`bind` makes one call and knows none of it.

## A start over replaces the database and keeps every entry

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/enrolment.rs
    - core/crates/keepclone-core/src/storage.rs
```

`start_over(location, secrets)` is for a device whose database will not
open, so it runs where no session exists and is not a command. It is
the third way a database is replaced, beside the rejoin and the move,
and the only one that keeps no row of the old one:

```yaml
reads first:   the keyring and the kept address. A store that refuses
               or is not there yet answers SecureStore, and nothing is
               removed: a keystore slow after boot must not cost the
               file while nothing could be bound to a new one
removes:       the database and its -wal, -shm and -journal, without
               opening it (Storage::remove)
binds:         a new database, migrated, with the address and then the
               settings id the kept keyring derives — the address first,
               so a write cut off between the two leaves a database
               bound to nothing rather than one Open cannot reach
keeps:         every secret-store entry, the token included
writes no:     device id. One minted here is one the account does not
               list; with none held, which row is this device's is the
               server's `current` flag (application/devices.rs)
```

The next `Start` reads the three things `phase_holding` reads: with the
token there it settles `Enrolled`, and `Open`'s bootstrap reads the log
from the start into an empty database, as a new device does; with the
token gone — the server's drop before the file broke — it settles
`NoAccount { cause: SignedOut }`, which is that drop's state. A keyring
that does not decode or no kept address binds nothing; the files go all
the same and the next `Start` settles `NoAccount` with no cause, the
connect screen. What is lost is what never reached the server.

**It is why `clear_account_data` can stay the crate's own.** The rule
that no shell may empty the database while the keyring stays is kept:
the database leaves while the keyring stays only here, and only to be
bound to that keyring's account again (`storage.rs`).

## A sign-out is not a revocation

```yaml
sign-out:     this device's own act. Every entry cleared, the kept
              address with the two keys, and every table emptied,
              `device_id` with them. The server is not
              told, so the row stays on the account's list until someone
              revokes it, and enrolling again adds a second one beside
              it.
revocation:   the server's. The token stops working, the engine records
              `signed_out` on the 401, and the database and the keyring
              stay exactly as they are — the unsynced notes on this
              device can still be read.
```

**A sign-out costs the device its id, and that is the point.** A device
that kept it would hand the same string to the next account it enrolled
on, and one server holding both accounts could read them as one person —
the correlation the per-account peer id is drawn against as well
([`document.md`](document.md)). A stale row and a device list that grows
by one per sign-out are cheaper than that: a row nothing answers on is
one the user can revoke, and the name they gave it stays with it, since
the device that comes back is a new row with no name.

Re-enrolling after a revocation is the rejoin above: the same account,
the same tables, the cursor back to zero and every stored note marked
for the re-read — the database was never cleared, so the id is the one
the account already lists.

## The passphrase changes no key

Setting one adds a second sealed copy of the same keyring, and removing
one drops that copy (ADR-0020). No record is re-encrypted, no epoch
moves, and nothing local changes — which is why it is instant however
much is stored.

**The document the server holds is what gets opened and rewrapped**, not
this device's copy of the keyring. A rewrap replaces the whole document,
so it has to be built on the one that is there; and opening it is what
proves the secret the caller gave. The recovery code is accepted
wherever the current passphrase is asked for, because a person who has
forgotten the passphrase has to be able to set a new one
(`doc/recovery.md`).

The Argon2id cost is named in `account/keys.rs` and written into the
wrap. The crypto crate compiles no cost in, on purpose: raising it later
invalidates nothing already stored.

## The server's device list carries no names

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account/devices.rs
    - core/crates/keepclone-core/src/account/labels.rs
```

A device's name is the user's text, so the server never sees one
(ADR-0001): `GET /auth/devices` answers rows of `id`, `device_id`,
timestamps and `current`, and the name lives in the account's own
`devices` record, keyed by `device_id`. `Account::devices` joins the
two; `Account::rename_device` writes the record and sends nothing.

**The two ids are different and a revocation takes the row id.** `id` is
the account's row for this device and `device_id` is what the device
calls itself. Revoking by the device id answers 404 and revokes nothing,
which looks exactly like a device already gone.

A name is never removed when a device is revoked. A name nothing on the
list matches is shown nowhere, and a device enrolling again under the
same id keeps what it was called.

## The lifecycle compiles for the browser, and that is what proves the port

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/enrolment.rs
    - core/crates/keepclone-core/src/api.rs
```

`Enrolment<H, S>` names no default type parameter and no adapter, so
`cargo clippy --target wasm32-unknown-unknown -p keepclone-wasm` compiles
the whole ladder in a build where `reqwest` does not exist. That line is
the mechanical proof that these calls go through the `Http` port; a
`NativeHttp` reaching into this module would fail it rather than showing
up in review.

The methods under the `Account`'s own `cfg` are `open_account`, which
hands back an `Account`, and the two only the native session calls: the
open that hands the database back with its refusal, and the
constructor that takes a database back without migrating it. The
`DeviceRow`, `ApiKeyRow` and `MintedKey` shapes in `api.rs` carry the
`cfg` too, since only the account's own commands read them.

### `Session`'s default ports are safe only behind the native gate

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/session.rs
```

`Session` carries the `Account`'s `cfg`, and its default ports depend
on it. `Session<S, H = NativeHttp, C = SystemClock>` is behind the same native
gate as `Application`, which is the only thing that makes those defaults
safe: `SystemTime::now()` *compiles* for `wasm32-unknown-unknown` and
panics when it is called, so a browser build that took the default clock
would be green here and dead on a phone's screen. When the gate comes
off — the task that lands a browser clock and a `fetch` adapter — **the
defaults have to go with it**, or the browser gets a session that
compiles and cannot tell the time.

## The phases a session puts in front of the ladder

The ladder above is what happens; the phases are what a shell is allowed
to ask for. `Session` says which one this device is in, from three
reads: the `KEYRING_ENTRY`, the `DEVICE_TOKEN_ENTRY` and
`account_settings_id` in `meta`. A device holding all three is
`Enrolled`; one missing any of them is `NoAccount`, which is also what a
keychain that lost the keyring looks like and is deliberately treated
the same.

```yaml
every phase: start, the phase, server info, the address verdict,
             sign-out
NoAccount:   create, enrol, the repair-and-enrol
Enrolled:    open, enrol again, the repair-and-enrol
Open:        every account command, plus the passphrase, the repair, the
             recovery kit and the API keys
```

There is **no locked phase**, because there is no lock in this product:
nothing gates an enrolled device from opening its account, the
passphrase is asked of a *new* device adopting the account's keys
("The passphrase changes no key" above), and `doc/encryption.md` says a
biometric gate is not built. `Enrolled` is where such a gate would later
go, and the name would not have to change.

**A device the server signed out lands where a device with no account
lands** — but only the token entry goes. The keyring and every record
stay: the unsynced work on the device exists nowhere else, and the
keyring is the only thing that reads it. The session does this itself on
seeing a refusal, a pass that ended `SignedOut` or an open whose first
sync did, in the answer that saw it, rather than waiting to be told, so
a refused call and the account's `signed_out` state reach the same
place. A keychain that refuses the removal does not keep the account
open: the token stays, and the next open over it drops again — from
the engine's record when a pass met the refusal, or from the server's
401 when an account call did, which an open made offline does not
reach. A note whose seal the store refuses does not keep the account
open either (`application-api.md`, "The server's drop always lands").
That is the same split the two secret-store entries exist for (ADR-0008).

**That state is recognisable, so `NoAccount` says when it is found.**
A bound database and a keyring with no token is what the drop leaves,
and it reads as `NoAccount { cause: SignedOut }` wherever it is found —
from the drop onwards, across restarts, until the device joins an
account again or signs out. A join cut off between binding the
database and writing the token leaves the same state and reads the
same. A sign-out removes all three and a fresh install has none, so
neither carries a cause. Revoked, inactive for 90
days and an unknown token are one bodiless 401 and one cause.

**A refused open leaves the session as it found it.** Every step of the
way in — the two secret-store reads, the server's address, the keyring
decoding, the engine built over the database, the first sync — hands
the database back with its refusal, and the session puts a lifecycle
back over it. So the next command is answered as on a session that
never tried: a keystore that answered late, a database that refused
once or a first sync that met an answer it could not read is followed
by an open that opens, and a sign-out goes through. Nothing on disk
changed. The phase stays `Enrolled`, unless the open was refused
because the keyring or the token is not there: then the three reads
run again and the phase moves to where the device stands, announced
once. A first sync that ends in an error still refuses the open; the
account it opened is closed again first. Leaving an open account, by
a sign-out or by the server's drop, cannot fail once the account is
let go of: the lifecycle takes the engine's database without
migrating it again.

The whole routing rule, the events and the vocabulary are on
[`application-api.md`](application-api.md).

## The live run

`core/crates/keepclone-core/tests/live_account.rs` drives the whole
lifecycle against a real backend: an account created, enrolled on,
opened and bootstrapped through the facade alone; a second device joined
with the recovery code and reading what the first wrote; a passphrase
set on one device letting another in; a wrong secret leaving no session;
a device revoked by its row id and finding itself signed out; and a
sign-out after which the same database cannot be unlocked. Every test is
`#[ignore]`d and fails rather than passing vacuously without
`KEEPCLONE_SERVER_URL` ([`doc/toolbox.md`](../../doc/toolbox.md)).

`tests/live_support/` enrols through these commands as well, so the
engine's live tests run on the same path a shell takes. The raw HTTP
left in it reads the server's log back — the one thing no client command
does, and what a test checking which names survive a cut needs.
