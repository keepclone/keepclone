# The account's lifecycle

Everything between a server address and an open account, and back out
again. It is the core's, not a shell's: a shell that had to do this
itself would have to speak HTTP and hold key material, which are the two
things the architecture keeps out of a shell (ADR-0038).

```text
src/ports.rs        SecureStore: two named entries a shell fills
src/device.rs       what this device knows about itself, in `meta`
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

## Where the four things a device holds live

```yaml
SecureStore, device_token:   the session. Revoked by the server, cleared
                             by a sign-out, and nothing else.
SecureStore, keyring:        every key the account has, as the JSON
                             document `unlock` returns. It opens records
                             and authorizes nothing.
meta, device_id:             a v4 UUID minted once per database and kept
                             across a sign-out, so signing in again is
                             the device the server already lists.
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

**Nothing in `meta` opens anything.** That is what lets a sign-out empty
the database and still leave the device recognizable, and it is why the
`meta` rows are not in the secret store: a keychain read may need the
user present, and none of these facts is worth waking them for.

## The ladder an enrolment climbs

```text
SD  Enrolment::enrol(base_url, api_key, secret)

  device            core                         server
    │ enrol(key, secret)                            │
    │────────────────>│ POST /auth/enrol            │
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
    │<── Enrolled ────┤ bind: the database, then    │
    │                 │ the two entries             │
```

**Nothing is written anywhere until the ladder has finished.** Every
refusal above leaves no token and no keyring in the secret store, which
is what `doc/encryption.md` means by "leaving no session behind".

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
same account:      the tables stay. The pull position goes back to zero
                   and a signed-out state is forgotten
                   (`keepclone_sync::rejoin`), so the log is read again
                   from the start.
another account:   `clear_account_data` drops every table, builds the
                   schema again and puts back the device id alone.
no row yet:        the same clear — a database with no fingerprint is
                   not this account's.
```

**There is no reconciler, deliberately.** A row the device has already
applied merges into the same state (ADR-0040), and the engine's horizon,
fork and tombstone machinery already answers a device coming back. What
this code does is put the cursor back; anything the engine then gets
wrong is a defect in the engine, not a gap here.

## A sign-out is not a revocation

```yaml
sign-out:     this device's own act. Both entries cleared, every table
              emptied, `device_id` kept. The server is not told and the
              device stays on the account's list.
revocation:   the server's. The token stops working, the engine records
              `signed_out` on the 401, and the database and the keyring
              stay exactly as they are — the unsynced notes on this
              device can still be read.
```

Re-enrolling after a revocation is the rejoin above: the same account,
the same tables, the cursor back to zero.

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

The one method under the `Account`'s own `cfg` is `open_account`, which
hands back an `Account` — and the `DeviceRow`, `ApiKeyRow` and
`MintedKey` shapes in `api.rs` carry it too, since only the account's own
commands read them.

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
