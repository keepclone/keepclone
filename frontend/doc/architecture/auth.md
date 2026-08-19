# Auth

The app opens on a sign-in gate when there's no stored session
(`presentation/auth/login_screen.dart`). It asks for a server address as well
as credentials — this is self-hosted software, so there's no host to assume.

A successful login stores a **never-expiring bearer token** in the platform
keychain via `flutter_secure_storage`, so you sign in once per device. That's
deliberately different from the device id in `key_value`, which identifies but
doesn't authorize, and lives in plain SQLite.

`App` builds the sync stack *after* login (it needs the server URL, the token
and the account's keys), which is why `SyncEngine` is constructed there rather
than in `main.dart`.

**A rejected token drops the app back to the gate, from wherever it is
noticed.** Being signed out is routine rather than exceptional — another
device revokes this one, or the server signs it out for inactivity, which
is load-bearing for tombstone collection
([ADR-0003](../../../doc/adr/0003-opaque-per-device-tokens.md)) — so the
reaction is not a thing each screen remembers. It happens once, in
`ApiClient._sendRaw`, which every authenticated call passes through:

```
401 on an authenticated client
  -> AuthModule tells AuthService.signOutAfterRevocation()
  -> session goes null
  -> the gate swaps to the login screen, SyncModule releases its stack
  -> throws SessionRejected, so the call that hit it still fails
```

Everything downstream already followed from that transition, so this
introduced no new state. `AuthModule` owns it, and
`AuthModule.authenticatedClient` is the only place in `lib/` the hook is
installed — `SyncModule` takes that method as its client factory rather
than building clients of its own policy.

That single choke point is also the app's only network seam. `App` takes an
optional `AuthenticatedApiClientFactory` — `null` in `main.dart`, a fake
transport in a widget test — and because every authenticated client is
built through `AuthModule`, supplying it replaces the transport for the
account API and for sync at once. The factory is *handed* the revocation
hook rather than installing one, so a faked transport still runs the real
reaction to a refused token.

**A client is anonymous or authenticated, and says which.** The status code
is not what distinguishes a revocation: a 401 means "your token is gone"
only if a token was sent at all. Rather than test that per call,
`ApiClient` has two constructors. `ApiClient.anonymous` serves the
endpoints reached before there is a session — `/server/info`, `/accounts`,
`/auth/enrol` — sends no `Authorization` header, and takes no revocation
hook, so a bad API key stays an ordinary `ApiException` with its
login-screen message and *cannot* be mistaken for a session ending.
`ApiClient.authenticated` carries one session's token and reports it being
refused.

**The token is fixed when the client is built, like the server address.**
Both come from one `Session` and stop being valid at the same moment, so
neither is a per-call argument: `SyncApiClient` and `AccountApiClient`
name endpoints and never mention tokens. That is also why there is no "no
token to send" case — the sync stack is assembled only once a session
exists and released when it goes, so the condition is unrepresentable
rather than merely handled. It used to be a fabricated 401, which made the
client's own local state look like a revocation.

**A refused token can outlive the session that sent it.** A reply arriving
after the user has enrolled again rejects the *previous* token, so
`AuthModule` compares the refused token against the current one before
acting. Without that, re-enrolling while a request was in flight would sign
out the session just created.

Two things a revocation deliberately does **not** do: it does not touch
local data or the keyring ([`keys.md`](keys.md)), and it does not explain
itself on the gate. **Nothing says it in words**, and that is deliberate on
both sides: the ambient status leaves `SyncSessionRejected` alone, because a
session that has ended is not a state a signed-out shell has anything to say
about, and what the user sees instead is the login screen the gate swapped
in. The outcome earns its place by what it stops — a revocation recorded as
a failed or unreachable sync — rather than by anything it puts on screen.

What becomes of unsynced edits after re-login is settled: enrolment marks
them, and the pass in
[`rejoining-an-account.md`](rejoining-an-account.md) filters them against a
fresh reading of the log.
