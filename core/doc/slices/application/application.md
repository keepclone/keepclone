# application — the facade

```text
src/lib.rs       version(); the re-exports that are the whole surface
src/crypto.rs    unlock, stretch_passphrase, the primitives; CryptoError,
                 UnlockError, StretchError — strings and byte slices
src/storage.rs   Storage over keepclone_storage::Storage; StorageError;
                 install_web_storage (wasm32 only)
src/ports.rs     SecureStore, its two entry names and its error — the
                 port a shell fills with the platform's secret store
src/device.rs    what this device knows about itself, as `meta` rows:
                 the device id it mints, the account it is bound to,
                 the server it syncs with — read by anyone, written by
                 the lifecycle alone
src/secret.rs    SecretString: a token, an API key or the recovery code
                 as a string that redacts itself and zeroizes on drop
src/api.rs       the account and auth endpoints over the Http port:
                 one request builder, one place a status becomes a kind
src/enrolment.rs Enrolment<H, S>: server info, create, enrol and its
                 ladder, the repair, sign-out, and open_account
src/server_address.rs  the verdict on a typed server address, read
                 with the parser reqwest sends with, and the rule it
                 decides: a credential goes to an address that is not
                 https:// only with the person's confirmation
src/colour.rs    what a note's stored colour paints (Keep's eleven, the
                 readable shade of any other hex, the control step) and
                 the fixed theme colours; theme() and note_colour(),
                 free of any cfg (ADR-0033)
src/account.rs   Account<H, C> (native only): open over the ports, the
                 settings record, bootstrap, a pass, the exit flush,
                 status; PassOutcome, AccountStatus, AccountError — the
                 engine's types restated here
src/account/notes.rs   notes: create, list, a session opened and closed,
                 NoteOperation, anchors; open notes brought up to what
                 each step of a pass stored
src/account/labels.rs  labels (purge strips notes), device names,
                 ForkNotice
src/account/copies.rs  the copy review's two keep-ones, each checked
                 and written in one transaction: the copy's content
                 onto the note, or the copy to the trash
src/account/keys.rs    the passphrase, the recovery kit and its flag
src/account/devices.rs the account's devices and API keys, the server's
                 list joined with the names record
src/application.rs     Application<H, C> (native only): the one owner of
                 an Account, dispatch, the projection and the events a
                 command or a pass raises
src/application/messages.rs  the vocabulary: Command, Reply, CoreEvent,
                 Failure, Card. Plain serde data, free of any cfg and of
                 every document type, so a browser build compiles it
src/application/views.rs     an open view: what each filter admits, the
                 four orders and their tie-breaks, and the card diff
                 that says which range moved
src/application/cards.rs     a note as the card a list draws and sizes
src/application/preview.rs   what a card draws of the body, under the
                 list's bounds or the trash's tighter ones
src/application/name_order.rs  the fold a reader expects names sorted by
src/application/notes.rs     the note commands, and the two ways a note
                 leaves
src/application/trash.rs     the trash emptied on the core's clock: the
                 instant on the schedule, held in memory and read
                 again where it may move, and the emptying at it and
                 at a start
src/application/editor.rs    the editor session: the note a screen
                 edits, every Operation it runs, undo and redo, the
                 carets the core holds, the two attachment operations,
                 and the refusals a shell answers
src/application/sync.rs      when a pass is due, the lifecycle a shell
                 feeds it, and the one event that says the core's
                 answer moved
src/application/calls.rs     what is out at the network: the one list of
                 commands parked on a call, serve, a command answered
                 now or parked, the 'static calls a binding sends,
                 arrived by ticket, the parked commands' answers
src/application/record.rs    the record pass parked at the network: its
                 steps, each ending in the open notes' refresh and its
                 events, one pass in flight, and the cancel
src/application/transfer.rs  the transfer pass parked at the network:
                 its steps, one pass in flight, and the cancel
src/application/orders.rs    the uploads handed to the shell under its
                 mover: the hand-out points, the file copies written
                 and removed, the start report, each answer, the
                 cancels
src/application/pass_log.rs  which pass endings are worth a line in the
                 person's log, and their words: a run of equal
                 endings is two lines, not one per pass
src/application/status.rs    ADR-0032's two axes, the severity, the
                 loudness ladder and the two remedies, the activity
                 latch and its floor, stale and stuck
src/application/rows.rs      the held rows, the quarantine, the retry
                 each offers, and the copies a fork kept with the three
                 ways a review of one ends
src/application/settings.rs  the account's settings and this device's,
                 typed and bounded
src/application/labels.rs    the label commands; the folding is the
                 document crate's and is never repeated here
src/application/devices.rs   the devices on the account, their names,
                 and the revocation this device is refused
src/application/session.rs   Session<S, H, C> in front of Application:
                 the three phases, what each refuses, the way onto an
                 account and off it, and EnrolmentError as a refusal
src/application/lifecycle.rs the open account's lifecycle commands —
                 the passphrase, the repair, the recovery kit, the keys
                 — each parked on its call: the first call, and the
                 reply or second call each answer leads to
tests/           the facade against the vectors, a file that survives a
                 close and a reopen, the account offline, device.rs and
                 enrolment.rs and account_keys.rs over the lifecycle,
                 account_sync.rs against the engine's FakeServer,
                 application.rs over the list half of the application
                 API, application_editor.rs over the editor half,
                 application_sync.rs over the schedule and the status,
                 application_record.rs and application_transfer.rs
                 over the parked passes, application_orders.rs over
                 the shell's mover with a hand-written fake mover
                 (support/fake_mover.rs), application_checked.rs over
                 a command's check in the transaction that writes it,
                 application_rows.rs over what is not moving,
                 application_account.rs over the settings, the labels
                 and the devices, application_label_race.rs over one
                 label changed on two devices at once, and session.rs
                 over the phases and
                 the secrets claim, and live_sync.rs,
                 live_convergence.rs, live_account.rs and
                 live_session.rs against a server (every test ignored;
                 live_session.rs names no crate but keepclone-core, and
                 the others share live_support/). support/ holds the
                 hand-written SecureStore fake every one of them
                 shares, and support/two_devices.rs — two devices of
                 one account over one fake server — beside it
```

## The rule that makes it a slice

**A binding sees this crate and nothing behind it.** Both bindings
depend on `keepclone-core` alone, so what this crate does not re-export
does not exist for a shell. The surface is what the shells need and no
more. The account is its first caller of the document and sync crates:
it restates the engine's outcomes and status in its own types, so a
binding matches on the facade's enums and not on the engine's. What an
`Account` caller passes beside a note (`Edit`, `LabelEntry`,
`AttachmentRef`) is re-exported at the root as the document crate
defines it: plain values with nothing behind them. The document's
stored `Note`, its `Line`, `Heading` and `Mark` are reached through
`keepclone_core::document_api`, because `application::messages`
declares four other types by those names: the editor's view a shell
renders ([`architecture/bindings.md`](../../architecture/bindings.md)).
The note's typed fields (`FieldWrite`, `Rank`, `CopyOrigin`,
`CopyCause`) are reached there too, beside the note that holds them.
The browser's side of the account arrives with the task that has a
caller for it.

**A note is edited through a session the account holds.** A shell opens
a note, sends operations and closes it; every operation's result is
stored at once, and after a pass each open session imports what arrived,
so a caret anchored before the pass resolves after it and the repair a
session writes on an import is stored and pushed like any edit. **Every
pass also seals what a session holds open**, which is how a note
somebody is writing reaches their other devices without being closed;
the seal reads the stored record and never the session, so the undo
stack and the carets survive it
([`architecture/application-api.md`](../../architecture/application-api.md)).

**The ports are generic, the defaults a shell's.** `Account::open` is
`reqwest` and the system clock; `Account::open_with` takes any `Http` and
`Clock`, which is how `tests/account_sync.rs` drives the facade over the
engine's `FakeServer` (included from `keepclone-sync/tests/support/` by
path, so both crates test against one fake).

**The lifecycle is on both targets; the `Account` behind it is not.**
`Enrolment<H, S>` names no default type parameter, so the whole enrolment
ladder compiles for `wasm32-unknown-unknown` — which is what proves its
calls go through the `Http` port rather than through `reqwest`. Only
`open_account`, which hands back an `Account`, carries that type's `cfg`.
The `SecureStore` a shell fills is this crate's own port, because the
lifecycle is the only caller with a secret to put anywhere.

**A shell drives the account through the application API, not through
`Account` directly.** `Application` is the single owner of an `Account`:
it takes one `Command`, answers one `Reply` and hands back the events
that command or pass raised, all of it plain serde data with no handle
and no callback crossing. A screen's list is a view the core projects
and windows, so the shell holds indices rather than notes.
[`architecture/application-api.md`](../../architecture/application-api.md)
is the specification. The module is a sibling of `account/` rather than a
crate of its own: both bindings already depend on this crate alone, so a
crate would buy a slice, an edge and a manifest and nothing else.

**When a pass is due and how a status reads are the core's, not a
shell's.** `Application` holds no timer and no thread: it answers when
it wants to be asked again, and the shell schedules that with whatever
its platform has and feeds lifecycle events back as ordinary commands.
The two axes of ADR-0032 arrive already classified, with the loudness
and the remedy derived, so a shell switches and never re-derives — the
defect two independent classifications would reintroduce.

**The account's lifecycle is the same API, one state in front.**
`Session<S, H, C>` owns what the device holds — a phase, the
`Enrolment` or the open `Application` — and takes the same `Command`
vocabulary through the same `dispatch`, so a shell has one entry point
from a server address to an open account and a bridge has one to build.
A command that does not fit the phase is refused rather than attempted.
The ports are given once, where the session is constructed, and default
to the platform's, which is what lets a native binding name this crate
and nothing behind it.

**`Account` is native only.** The engine sends through `reqwest`, which
does not build for `wasm32-unknown-unknown`; the browser's `fetch`
adapter is F099's. Its async methods must be awaited inside a tokio
runtime, because `reqwest` drives its connections on tokio's reactor.

## Why the primitives are here and not only the unlock

The vectors have to pass through both bindings, and a binding sees only
the facade. Exposing the unlock alone would test six primitives through
one call, and a failing vector would then not say which one moved.

## What crosses, and how

Strings and byte slices in, owned `Vec<u8>` and `String` out; errors are
enums a binding matches on, with a message for the person behind the
shell. `install_web_storage` is `cfg(wasm32)` only: the Flutter binding
must not reference it, because `cargo clippy --all-targets` compiles that
crate natively and the function does not exist there.
