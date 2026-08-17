# auth — what may reach an account, and how it proves it

API keys, devices and their tokens, the filter that checks one, and the
sweep that signs an inactive device out.

```text
AccountKey, AccountKeyService     the key a person copies to a new device
Device, DeviceService             the enrolled device, and its token
OpaqueSecrets                     issues and hashes both kinds of secret
DeviceTokenAuthFilter             the check, on every authenticated call
DeviceDirectory                   the one question sync is allowed to ask
InactiveDeviceSignOut             the sweep that retires a silent device
AuthenticatedDevice               who is calling, as every controller sees it
```

## It imports no other slice, and that is a property

Nothing here reaches `account/`, `sync/`, `server/` or `config/`. It is the
bottom of the graph, which is what lets everything else take
`AuthenticatedDevice` from it without a cycle — and the cycle is not
hypothetical: the layout this one replaced had `auth/` owning no tables, so
it reached into two other packages and both reached back
([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md)).

**Keep it that way.** An import from here to anywhere is the first move of
that regression, and it will look reasonable at the time.

## What it publishes

`AuthenticatedDevice` is what a controller takes instead of an account id
from a request. `AccountKeyService.mint` is how `account/` gets a first key.
`DeviceDirectory` is the narrow class `sync/` asks — which devices still
exist, and which enrolled since a moment — rather than reading devices
itself.

## What a change here obliges

**Hashing is SHA-256 and deliberately not a password hash.** Both secrets
are 256-bit random values this server issued; stretching buys nothing
against a search space that size and costs on every request
(`backend/doc/architecture/authentication.md`).

**A token never expires**, and the sign-out sweep is the only thing that
retires one. Changing that changes what an offline client can assume, which
is a wire decision rather than a local one.
