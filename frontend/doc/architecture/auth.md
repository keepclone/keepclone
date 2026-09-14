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

## Signing out

**Signing out stops every writer, empties the device, and only then drops
the session** (`AuthService.signOut`). The clear is a moment and a writer is
not: a flush still applying a pulled page, a transfer pass storing a blob or
a debounce firing, left running, writes the account back into a database
that has just been emptied and unbound — and a session going null, which is
what suspends sync, can only come after the clear. The next account to enrol
would find those rows, and its first pull would start from a cursor in
someone else's log. Dropping the session first instead would leave a process
killed in between signed out with a readable copy.

```text
SD  signing out
AccountScreen      NoteService / SyncModule   AuthService              database
 tap sign out ─────────────────────────────▶ settleAccountDataWriters
                    notes settle ◀──────────  (registration order)
                     closed editors' settles finish; their snapshots queue
                    sync settle ◀───────────
                     the debounce buffer ────────────────────────────▶ rows
 counts, dialog (a settling edit or picture and a buffered one are counted)
 confirm ──────────────────────────────────▶ signOut
                    notes stop ◀────────────
                     waits for settles and a launch release under way
                    sync stop ◀─────────────
                     queue: drop the buffer, wait for a snapshot being taken
                     scheduler: close the client and the blob service,
                                wait for flush, pass and a blob being kept
                                               clear ──────────────────▶ empty
                                               keyring and session stores
                                               session = null
 gate swaps to the login screen

 a stop or a clear throws:  bind the database to the session's account if
                            the clear unbound it, resume every stopped writer
                            in reverse, each on its own, rethrow — the device
                            stays signed in; a failed rebind or resume is
                            logged and does not replace that error
```

**What writes is a registration, not an import.** `auth/domain` declares
`AccountDataWriter` — `settle`, `stop`, `resume` — and `app.dart` registers
two with `AuthService.addAccountDataWriter`: an adapter over `NoteService`
first, then `SyncModule`. Auth imports neither, and notes imports nothing of
auth; the adapter is the composition root's. Not a constructor argument,
because `AuthService` is built and restored in `main.dart` before any module
exists; not an order written into the account screen, because the next
caller of `signOut` would not know it.

**Notes is a writer** for two reasons that outlive their screens: a closed
editor's settle (the trap below), and the launch's release of held versions,
which seals a copy's pictures with nobody waiting. Stopping notes refuses no
edit — none can start while the account screen covers the list every editor
is opened from — it waits. **Notes goes first** so a settle finishing while
sync still runs queues its snapshot normally, and sync's settle then makes
that buffer durable; the other way round the dialog would count before the
edit reached the buffer.

**Sync stops by cutting off, not by releasing.** A release waits for the
flush and then closes the client; signing out closes the client first and
waits for the flush and the transfer pass to unwind, so it takes as long as
local work and never as long as the server
([`sync-scheduler.md`](sync-scheduler.md)). A picture a drawing is still
fetching is neither, so the cut-off closes the session's `BlobService` too,
and a download answered after it is not kept
([`attachments.md`](attachments.md)). The queue drops what it buffers
rather than flushing it: the dialog already made it durable and counted it,
and a stop that wrote would be a writer the clear races. A session change
afterwards reopens the queue, which is how the next sign-in syncs and takes
edits again.

**The dialog settles before it counts, and opens either way.** Nothing
settling costs nothing; a seal costs its second or two of local work, which
the tap already waited for in reading three counts. Settling and stopping
both wait on closed editors' saves with no time limit, so a save that never
finished would keep the dialog from opening and hold up the stop — on
purpose, because a timeout on either alone would not help: the other would
still wait on the same save. A settle that throws —
the buffer cannot be written, typically on a full disk, which is when
someone may most want to leave — is logged, and the dialog adds that some
recent changes could not be saved and will be lost. A sign-out that throws
is logged and said in a snackbar; the device is still signed in and syncing.
Every stopped writer is resumed on its own: one whose resume throws is logged
and the rest still resume, so a single failure neither leaves the others
stopped nor stands in for the error that made the sign-out fail.

A kill during the stop leaves everything as it was. A kill after the clear
restarts signed in over an empty, unbound database, which `restore` binds to
the session's account before it syncs
([`rejoining-an-account.md`](rejoining-an-account.md)). What stays open is a
secure-storage clear that fails after the database clear: the device is then
signed in over an empty database, and if the keyring store had already gone,
the next launch lands on the recovery gate. Visible rather than silent, and
accepted.

### A closed editor still writes, so signing out has to wait for it

```yaml
trap:
  binds:
    - frontend/lib/auth/domain/auth_service.dart
    - frontend/lib/sync/sync_module.dart
    - frontend/lib/notes/domain/note_service.dart
    - frontend/lib/notes/domain/editor_session.dart
```

"No editor can be open under the account screen" is true and does not mean
nothing of an editor is running. `EditorSession.dispose` starts its settle
without awaiting it, because nothing may delay a screen closing, and the
settle waits for every write the session still had going — a photograph
being sealed takes seconds — before it ends the session. So back, the
account screen and "Sign out and delete" all fit inside one settle.

What lands late is not harmless. `DocumentRepository.store` is an upsert, so
a late keystroke re-creates a plaintext document row for a note the clear
removed; a late attach writes a blob row and its bytes; ending the session
seals a copy's pictures before it releases a held version. Each of those is
one account's content left readable on a device that was just signed out,
and the next account to enrol would find it.

So the settle is handed to `NoteService.trackSettle`, which holds it until it
ends, and `stopWriting` waits for every one still running. Anything else that
goes on writing after its screen is gone has to be reachable the same way:
registered as an `AccountDataWriter`, or waited for by one.
