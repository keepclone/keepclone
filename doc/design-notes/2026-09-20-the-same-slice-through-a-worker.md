# The same slice through a worker: what the vocabulary costs to cross

- **Area**: client
- **Date**: 2026-09-20
- **Occasion**: `U010` — U008's slice rebuilt behind a `postMessage`,
  before `F100`'s units are written down

## The question

[Working over the bridge](2026-09-20-working-over-the-bridge.md) answered
four questions about `flutter_rust_bridge` and ended by proposing an
application API: commands in, one event enum out, projections in windows
with changed ranges, ids rather than handles. The proposal's whole claim
is that **one API serves both shells**, and the half that had never been
run was the web one.

[The cut note](2026-09-20-shell-over-the-core-the-cut-and-the-order.md)
states the rule the shape is held to — *what a message can carry, a
worker can carry too* — as a rule, not as a result. A Web Worker enforces
it where a bridge only asks for it: everything crossing `postMessage` is
structured-cloneable, so a shape that will not cross does not compile
rather than merely reading badly.

Six questions, and all six are answered below:

1. does the vocabulary cross a `postMessage` unchanged, or does the web
   side need a second shape;
2. does the page get typed access to it, or does it read `foo["bar"]`;
3. what replaces U008's actor thread, its `mpsc` queue and its tokio
   runtime;
4. what does the crossing cost, against the bridge's numbers;
5. what does it take to get `Account` onto `wasm32` at all;
6. does OPFS carry it — the real storage, in a real worker.

A second throwaway slice was built to answer them. It is on branch
`doc/U010-worker-twin-of-the-bridge-proof`, cut from U008's so the
message file is one `cp` away and `git diff` prices every change, and it
is not coming back. What comes back is this page.

## What was built

```text
CD  where the state lives                    (║ = thread boundary)

 U008, one process                     U010, one page and one worker
 ┌──────────────────────┐   ┌───────────────┐    ┌──────────────────┐
 │ Dart UI isolate      │   │ page (main)   │    │ dedicated worker │
 │   api.rs free fn ─┐  │   │  Client.send  │    │  onmessage       │
 │                   ║  │   │   postMessage ┼────┼─▶ MAILBOX        │
 │  actor thread     ║  │   │               │    │   SLICE (!Send)  │
 │   mpsc + reply Sender │  │  onmessage ◀──┼────┼── postMessage    │
 │   tokio Runtime      │   └───────────────┘    └──────────────────┘
 │   Devices (!Send)    │         ║ the only thread boundary
 └──────────────────────┘
```

```yaml
core/spike/worker/
  Cargo.toml        cdylib + rlib; tsify-next 0.5.6, serde-wasm-bindgen
                    0.6.5, wasm-bindgen 0.2.128, all pinned exactly
  src/messages.rs   api.rs copied and made to cross          336 lines
  src/slice.rs      devices.rs copied, runtime removed       741 lines
                    + 5 tests and one by-hand timing
  src/lib.rs        the wasm-bindgen surface and the mailbox 196 lines
  page/worker.js    38 lines: init, start, route onmessage
  page/main.ts      the page — the only consumer of the .d.ts
  page/tsconfig.json  strict, typescript 5.9.3, no bundler, no framework
  check/run.mjs     the headless runner, modelled on check.mjs
```

The four steps the slice has to show — a window of cards, a note opened,
an edit typed into it, a second account's edit landing in that open note
with no reopen — pass headless in both browsers, with cross-origin
isolation on and SQLite on the OPFS sync-access-handle pool.

## 1. The vocabulary crosses; what changed is what frb had forced

`api.rs` is 337 lines and `messages.rs` is 336. The diff is 245 lines in
and 246 out, and every one of them falls into five groups.

**The free functions become a sum type.** 129 lines of `pub fn
open_view(...) -> Result<String, SpikeError> { actor::open_view(...) }`
are gone. On the bridge the command set *is* a list of functions, because
the generator writes a Dart method per function. A worker has one entry
point, so which command this is has to be a value:

```rust
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Command {
    Ping,
    OpenView { sort: ViewSort, filter: ViewFilter },
    ViewWindow { view_id: String, offset: u32, count: u32 },
    Edit { note_id: String, operation: Operation },
    …
}
```

This is not a cost of the worker. It is the same list, written once
instead of once per call, and it is what the proposal already says the
API is.

**The two readings of the event collapse to one.** `api.rs` carried
`CoreEvent` — a struct with a `kind` and five nullable fields — *and*
`CoreSignal`, the same event as an enum with fields, because frb turns
the second into `freezed` classes and U008 had to price that. There is no
such fork here. `#[serde(tag = "type")]` is a discriminated union in
TypeScript with nothing installed and nothing generated beyond the
ordinary build, so only the reading U008 recommended survives. Three
declarations in `api.rs` — `CoreEvent`, `CoreEventKind`, `CoreSignal` —
become one.

**The wide operation struct becomes the enum it always was.**

```rust
// api.rs — the shape frb forced                  7 fields, 6 nullable
pub struct OperationDto {
    pub kind: OperationKind,
    pub at: Option<u32>, pub end: Option<u32>, pub text: Option<String>,
    pub line: Option<u32>, pub mark: Option<MarkDto>,
    pub checked: Option<bool>,
}

// messages.rs — what the facade's NoteOperation already is
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Operation {
    InsertText { at: u32, text: String },
    DeleteText { at: u32, end: u32 },
    ToggleMark { at: u32, end: u32, mark: Mark },
    …
}
```

U008's note calls the wide struct "the string-keyed map in typed
clothing" and its conversion into the facade's enum was thirty lines of
`ok_or_else(missing("at"))`. Here nothing can be missing, so nothing is
checked, and `Failure::OperationIncomplete` is a variant **no code path
reaches** — left in the file as the shape of what the bridge had to
guard.

**The error becomes a variant of the reply.** `api.rs` has `SpikeError {
message: String }` and says the real variants are the gate's. A worker
has no exceptions to throw across, so a refusal is data either way; once
it is data, there is no reason for it to be a string:

```rust
pub enum Reply { …, Refused { failure: Failure } }
#[serde(tag = "kind")]
pub enum Failure { NoSuchView { view_id: String }, Account { … }, … }
```

The page then narrows a refusal on the same `switch` it narrows a
`NoteChanged` on.

**Two additions the proposal has and U008 does not.** `close_view`,
because a view is state the core holds and a screen that never closes one
leaks a projection per navigation; and `origin` on the event, so the
editor can tell its own keystroke coming back from another device's edit.
Both are the cut note's, confirmed here rather than discovered.

**What did *not* change**: `CardDto`→`Card`, `NoteDto`→`Note`, `LineDto`,
`SpanDto`, `MarksDto`, `EditDto`, `Heading`, `Mark`, `ViewSort`,
`ViewFilter`, `Device`, `PassOutcomeDto` — twelve types, field for field,
`Option<String>` and `Vec<LineDto>` and all. **The `Dto` suffix is the
only edit.** `Vec<T>`, `Option<T>` and nested structs cross structured
clone as they cross frb.

> **Answer to 1**: yes, unchanged. Every difference between the two files
> is frb's shape being dropped, or the proposal's own additions — not one
> is the web side needing a shape of its own.

## 2. The page reads `card.labelCount`, and a rename breaks its build

`tsify-next` puts the `.d.ts` inside `wasm-pack build`'s output, so there
is no second generator and nothing to keep in step. What comes out:

```typescript
export type CoreEvent =
  | { type: "viewChanged"; viewId: string; from: number; to: number;
      origin: Origin }
  | { type: "noteChanged"; noteId: string; origin: Origin }
  | { type: "statusChanged" };

export type Origin =
  | { type: "local"; commandId: number }
  | { type: "remote" };

export interface Card {
  id: string; title: string; preview: string; pinned: boolean;
  colour: string | undefined; labelCount: number;
  showsCheckboxes: boolean;
}
```

`main.ts` imports those types and nothing else — it never touches the
wasm module, which lives in the worker. The whole reply surface is one
generic:

```typescript
type Of<K extends Reply["type"]> = Extract<Reply, { type: K }>;
send<K extends Reply["type"]>(command: Command, want: K): Promise<Of<K>>;
```

so `send({ type: "viewWindow", … }, "window")` is typed as the `window`
variant and `reply.cards` is `Card[]`.

**The rename experiment**, run once and reverted. `label_count` renamed
to `labels_on_it` in `messages.rs`, `wasm-pack build`, then `tsc`:

```text
main.ts(139,16): error TS2551: Property 'labelCount' does not exist on
                 type 'Card'. Did you mean 'labelsOnIt'?
main.ts(141,38): error TS2551: Property 'labelCount' does not exist on
                 type 'Card'. Did you mean 'labelsOnIt'?
```

This is the property `ts-rs` and `specta` could not have given without a
gate line proving the checked-in output was current: here the output
*is* the build's, so it cannot go stale.

> **Answer to 2**: typed, and load-bearing. A field renamed in Rust is a
> TypeScript error in the ordinary build, with no generator step to
> forget.

## 3. The worker is the actor; the runtime disappears with nothing in its place

U008's `actor.rs` is 271 lines and exists for one reason: `FakeServer` is
an `Rc<RefCell<…>>` and `rusqlite::Connection` is not `Sync`, so `Devices`
is `!Send` and had to live on one thread reached by messages. It carries
a `std::thread`, an `mpsc::Command` enum with a reply `Sender` per call, a
`static OnceLock<Mutex<Sender>>`, and a current-thread tokio `Runtime`
every pass was `block_on`'d against.

`lib.rs` is 196 lines and has none of those. Each of the four has an
answer:

```yaml
the thread:        the dedicated worker. `Devices` is still !Send and
                   that costs nothing — a worker is one thread already
the mpsc queue:    a thread_local VecDeque, because `onmessage` does not
                   serialise for you: a command may await, and the next
                   one arrives regardless. This is the one piece that
                   had to be written rather than deleted — 20 lines
the reply Sender:  the envelope's `id`. A worker has no channel to hand
                   over, so the reply address is data: { id, command }
                   in, { type: "answer", id, reply } out
the tokio Runtime: nothing. `sync_pass` is `async fn` and
                   `wasm_bindgen_futures::spawn_local` puts it on the
                   worker's own event loop
```

The claim to falsify was that the runtime disappears with nothing taking
its place, and the case that would have shown otherwise is a real
`sync_pass`. It runs — two devices over one fake server, a push, a pull,
and the merge landing in an open note. **No executor is linked into the
wasm build.** `wasm-bindgen-futures` is a shim over the event loop, not a
reactor.

What the mailbox buys is visible in the report: the page fires its
commands without waiting, and every reply comes back matched, in order,
with the events raised by each command posted before its answer.

> **Answer to 3**: the worker is the thread, the mailbox is the queue,
> the envelope id is the reply channel, and the runtime is gone.

## 4. The numbers

Each figure is the median of 5 runs, a run being 100 empty round trips or
40 keystrokes after a 20-round-trip warm-up. The machine was running
other agents' builds throughout, and the brackets are the spread of those
medians across four separate sittings — load, mostly. The verdicts below
turn on factors of thirty, not on the spread.

```yaml
empty round trip, page → worker → page, ms:
  chromium (headless shell):        [0.059 – 0.224], typically 0.07
  firefox 153.0.4:                  [0.065 – 0.216], typically 0.17
  U008, frb asynchronous:            0.129
  U008, frb + the actor's channel:   0.158
  U008, frb #[frb(sync)]:            0.012

one keystroke, ms, release build, 8-13 notes in the account:
  chromium, one view open:          [12.0 – 25.1]
  chromium, no view open:           [ 9.8 – 18.7]
  firefox,  one view open:          [17.8 – 42.6]
  firefox,  no view open:           [16.0 – 29.5]

the same operation, the same code, no browser and no boundary:
  native release, one view open:      1.166
  native release, no view open:       0.329
  native debug,   one view open:     10.307
  native debug,   no view open:       3.216
  U008, release, inside Rust:         0.348  ← the same number as 0.329
```

Two readings come out of that table.

**The crossing is not the story.** An empty message round trip is 59–224
µs, against frb's 129 µs asynchronous and 158 µs with the actor's channel
under it — the same order, and cheaper than the bridge's default call on
a quiet machine. Both are three orders of magnitude inside a 16 667 µs
frame. `#[frb(sync)]`'s 12 µs is still the fastest thing measured and
U008 was still right to refuse it.

**The wasm build is the story.** The same `edit` that costs 329 µs as
native release code costs 9 800–29 500 µs in the browser: **a factor of
thirty to ninety**, and the only difference is the compiler target. It is
not the projection loop — closing every view barely moves the browser
number, while natively it is most of the cost. What is left is U008's own
finding, which this spike reproduces on a worse machine:

> `edit_note` writes the whole document to storage on every operation,
> which is 348 µs of the 787 µs keystroke.

On OPFS, behind a synchronous access handle, that whole-document write is
what 10–30 ms buys. **A shell that sends one command per keystroke will
drop frames in the browser**, and no amount of work on the boundary
changes it. This is unit 2's to fix, and it is now urgent rather than
noted: the fix is the same on both shells, and the browser is where it is
visible.

### The bundle

```text
                            module      gzip -9   brotli q11
keepclone-wasm  raw        2731 KiB     888 KiB      667 KiB
keepclone-wasm  wasm-opt   1733 KiB     722 KiB      551 KiB
the spike       raw        7429 KiB    2198 KiB     1544 KiB
the spike       wasm-opt   5049 KiB    1986 KiB     1389 KiB
```

Loro's share was not taken by rebuilding at `a2fbb59` as the plan set
out — the machine's disk had no room for a second target directory — but
by reading the wasm name section and attributing each function body to
the crate that wrote it, which is the better measurement and answers
F103's open question outright:

```text
the spike (5576 KiB of code section)   keepclone-wasm (1910 KiB)
  loro                2986 KiB  53.6%    sqlite (all names)  ~1500 KiB
  sqlite               681 KiB  12.2%    keepclone-crypto        80 KiB
  the spike itself     315 KiB   5.7%    the binding itself      32 KiB
  keepclone-sync       169 KiB   3.0%    wasm-bindgen            31 KiB
  keepclone-document    77 KiB   1.4%    loro                     0 KiB
  keepclone-crypto      76 KiB   1.4%
```

F103's result says "the wasm bundle now carries Loro… nothing measured
what it costs the bundle." **It carries none.** There is not one Loro
symbol in `keepclone_wasm.wasm`: the dependency is in the graph, but
nothing reachable from the binding's exports calls into it, and the
linker drops the code. The shipped browser bundle is SQLite and a little
crypto.

What is true is the other half: **the moment a browser caller reaches the
account, Loro arrives — 2986 KiB of code, 53.6 % of the spike.** That is
F099's bill, and it is worth knowing before the first line of it is
written. Recorded as a trap on `core/doc/architecture/bindings.md`.

## 5. What keeps `Account` off `wasm32`: 24 hunks, and only one is real work

The whole patch is 27 lines added and 19 removed across six files. Every
hunk:

```yaml
lib.rs, 3 hunks:      the cfg on `mod account;`, on the `pub use
                      account::{…}` block, and on the `keepclone_document`
                      and `keepclone_sync::Clock` re-exports. Deleting
                      them is the patch; `SystemClock` keeps its cfg
Cargo.toml, 2 hunks:  keepclone-document moves out of the native-only
                      target block. It was already in the wasm graph
                      through keepclone-sync, so this changes no
                      dependency, only whether the facade may name it
api.rs, 5 hunks:      the cfgs on DEVICES_PATH, KEYS_PATH, DeviceRow,
                      ApiKeyRow, MintedKey — "native while the Account
                      is", and so native for no other reason
enrolment.rs, 2:      the cfgs on OpenedAccount and on the impl block
                      holding `open_account`. Both are generic over H
                      and C already
storage.rs, 2 hunks:  the cfgs on into_inner/from_inner, which
                      `Account::open_with` needs
account.rs, 10:       the only hunks with thought in them, below
```

`account.rs` is where the real answer is, and it is smaller than the task
assumed. Three things:

```yaml
NativeHttp:   the import gets a cfg. Nothing else — the `Http` port is
              `fn send(&self, …) -> impl Future<…>` with no Send bound
              (keepclone-sync/src/ports.rs), so a !Send browser future
              satisfies it exactly as written. Confirmed, not assumed:
              the fake server's `async fn send` returns a ready value
              and the whole slice is !Send
SystemClock:  keeps its cfg, and `use std::time::{SystemTime, …}` gains
              one. This is the hazard: SystemTime::now() *compiles* for
              wasm32-unknown-unknown and panics when called, so a
              browser build that took the default would be green and
              dead. The spike uses ManualClock throughout
Account<H,C>: the declaration forks, because its two defaults are
              `NativeHttp` and `SystemClock` and neither exists there.
              The two declarations are identical but for those defaults.
              A real port deletes the defaults and makes every caller
              name its ports; that reaches the crate's tests, which a
              throwaway patch must not touch
```

**What F099 must supply, and what it must not.** No `fetch` adapter was
written here — it is F099's, and the port it has to satisfy is quoted
above. What the patch shows F099 needs beyond that adapter is exactly
one more thing, and it is the one that fails silently:

> a browser `Clock`. `Date.now()` behind `keepclone_sync::Clock`, handed
> to `Account::open_with` by name. `SystemClock` must never reach a
> browser build, and the type system will not stop it — deleting the
> default type parameters is what would.

## 6. OPFS carries it, and a note survives the worker being killed

`install_web_storage().await` once per worker before the first `open`,
per `storage.md`'s trap, then `Storage::open("spike.db")` on the
`opfs-sahpool` VFS for device *here*, `:memory:` for device *there*. Both
browsers report `crossOriginIsolated` true on the page and in the worker,
with the two headers parsed out of `frontend/nginx.conf` rather than
copied — the deployment already sends them.

The page then kills the worker with `terminate()`, starts a fresh one on
the same database, and reads the note back: title, body, the second
device's merged text and all. The pool VFS holds a synchronous access
handle per file and the terminated worker has to let go before the next
install can take them, so the page waits 500 ms between the two — a real
shell that reloads a tab has the same window and nobody has looked at it.

One thing here is **not** what a shipped browser may copy: the spike
stashes the account's keyring in the database's own `meta` table, in the
clear, so a second worker can read what the first one wrote. A shipped
browser puts it in origin storage under a WebCrypto-wrapped key — that is
what `SecureStore` is for.

> **Answer to 6**: yes. Two databases in one worker's pool did not fight,
> so the memory fallback the task allowed was not needed.

## The finding nobody went looking for

**A note that is open on a device is pushed by no pass.** `close_note`
is what seals the session — "what it owes is sealed on the next pass" —
so while an editor holds a note open, every keystroke stays local. Two
devices, one account, one fake server:

```text
create a note, edit it, leave it open
  pass on here   → Completed        here: 1 note
  pass on there  → Completed        there: 0 notes
  pass on there  → Completed        there: 0 notes
close the note
  pass on here, pass on there       there: 1 note
```

This surfaced as the spike's step 4 failing with *"no note with this id
on this device"*, and it is not a spike artefact: it is the facade's
behaviour, reproduced natively in
`slice.rs::a_note_left_open_is_pushed_by_no_pass`. Every shell keeps the
editor open while the user types, so as it stands **nothing the user is
currently writing reaches their other devices**, however often a pass
runs. Keep syncs an open note live.

Whether the fix is a periodic seal, a seal per pass, or a `flush` on the
facade is unit 2's call. It is listed as still open below because this
spike is not the place to decide it.

## Outcome

```yaml
principles: none
decisions: none — F100's gate owns them; this page is its evidence
proposals:
  - the application API of the bridge note crosses a worker unchanged;
    twelve of its types are identical field for field, and every
    difference is frb's shape being dropped. One API for both shells is
    confirmed, not assumed
  - take tsify-next for the web binding's types: the .d.ts is an output
    of the ordinary wasm-pack build, so it cannot go stale, and a field
    renamed in Rust is a TypeScript error
  - internally tagged sum types (#[serde(tag = "type")]) for commands,
    replies and events; a refusal is a variant of the reply union, not a
    thrown string
  - the web shell needs no actor: the worker is the thread, a mailbox is
    the queue, the envelope id is the reply channel, and no async
    runtime is linked into the wasm build
  - close_view and the event's origin are confirmed by use, not argued
  - unit 2 must fix the per-operation whole-document write before a web
    shell is usable: 10-30 ms per keystroke in the browser against 0.33
    ms native, same code
  - F099 needs a browser Clock as well as a fetch adapter, and deleting
    Account's default type parameters is what stops SystemClock reaching
    a browser build and panicking
  - ADR-0038 r5 stands: the OPFS VFS in a dedicated worker, installed
    once before the first open, carried the whole slice
tasks:
  - F100  unit 2 builds the API; the keystroke cost is now its first
          problem, not a note in its margin
  - F099  the browser Clock above, alongside the fetch adapter
records:
  - a trap on core/doc/architecture/bindings.md: the wasm bundle carries
    no Loro today, and carries 3 MB of it the moment a caller reaches
    the account
still_open:
  - how an open note is sealed for sync — periodic, per pass, or a flush
    on the facade. Today it is only on close, and no shell closes
  - whether the whole-document write per operation is replaced by a
    delta or by a debounce, and where
  - back-pressure on the event stream during a large pull, left open by
    the bridge note and untouched here
  - the caret offsets question U009 holds: the page measured in UTF-16
    and Rust in scalars, and the spike types ASCII only
  - what a page does with the 500 ms window where a terminated worker
    still holds its OPFS handles
```
