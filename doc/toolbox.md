# The toolbox

Which command answers which question in this repository: the toolchains,
and the by-hand checks. What it is for, who reaches for it, and one or
two invocations you would actually type.

**The tools are not in this repository.** The records this project keeps
— its decisions, its slice registries, its traps, and what governs a
path — are read by [`cairn`](../../cairn/README.md), and its board by
[`roady`](../../cairn/roady/README.md). Both are sibling checkouts, and
each has a toolbox page of its own:

| Question | Where |
| -------- | ----- |
| What should I work on, and where does everything stand? | [roady](../../cairn/roady/doc/toolbox.md) |
| Where is that task, and how do I make or move one? | [roady](../../cairn/roady/doc/toolbox.md) |
| Is the board still honest? | [roady](../../cairn/roady/doc/toolbox.md) |
| This task is reviewed: finish it | [roady](../../cairn/roady/doc/toolbox.md) |
| Where is the board, and which task procedure do I follow? | [roady](../../cairn/roady/doc/toolbox.md) |
| What will the harness refuse before it runs? | [cairn](../../cairn/doc/toolbox.md) |
| What governs this path, and who else is in it? | [cairn](../../cairn/doc/toolbox.md) |
| What governs this file, and what does this decision rest on? | [cairn](../../cairn/doc/toolbox.md) |
| Which slice is this, and what may it reach? | [cairn](../../cairn/doc/toolbox.md) |
| What got in the way, and has nobody judged it yet? | [cairn](../../cairn/doc/toolbox.md) |
| Which design or audit procedure do I follow? | [cairn](../../cairn/doc/toolbox.md) |

Every one of those is run as `cairn <group> …` or `roady <group> …`.
Both are on the `PATH` and find this repository by walking up for
`.cairn/`, the way git finds `.git`, so where they are installed is not
something this page has to know. A procedure is asked for by name the
same way — `roady skills list`, `cairn skills list` — and never by a
path into a checkout that may have moved. The pre-commit hook runs the
three checks that guard these records.

What is left is this repository's own, and nothing checks that a row
here is still true but a reader:

| Question |
| -------- |
| [Is the code still good?](#is-the-code-still-good) |
| [Does the running stack actually work?](#does-the-running-stack-actually-work) |

---

## Is the code still good?

`fvm` runs from inside the tree that pins Flutter — `mobile/`, with its
own `.fvmrc` — and nowhere else, which is why each line below carries
its own `cd`; the shortened form is what
`cairn guard bash` exists to refuse. These are the lines
[`CLAUDE.md`](../CLAUDE.md) carries, and it carries them because they
were got wrong twice
([P003](../../cairn/doc/principles/P003-repeated-violation-becomes-a-guard.md)).

### `cd backend && ./gradlew test`

**Who** both · **Reference**
[`backend/README.md`](../backend/README.md#develop)

Unit and integration tests. The integration half runs against a real
Postgres in Testcontainers, so it needs a Docker daemon — a failure that
reads like a connection error is usually a daemon that is not running,
not a broken test. The build downloads and pins its own JDK, so there is
nothing else to install.

Gradle answers `UP-TO-DATE` from its cache and runs nothing; a baseline
uses `./gradlew test --rerun-tasks`.

```sh
cd backend && ./gradlew test
cd backend && ./gradlew test --rerun-tasks
```

### `python3 -m unittest discover -s bin/tests`

**Who** both · **Reference** [`cairn/README.md`](../../cairn/README.md#tests)

`cairn`'s own suite, standard library only. It carries the backstops
the two hooks cannot give: a commit made with `--no-verify` and a clone
where nobody ran the install line both slip past the pre-commit hook, and
this suite runs the same checks over this repository anyway. Every one of
them reads.

```sh
python3 -m unittest discover -s bin/tests
```

### A cargo target serves one checkout

```yaml
trap:
  binds:
    - core/.cargo/config.toml
```

Every core row below builds into `core/target` of the checkout it runs
in. Pointed at by a second checkout, through `CARGO_TARGET_DIR` or a
`build.target-dir` in `core/.cargo/config.toml`, that target hands the
second checkout code the first one compiled, and cargo says nothing:
a plain run prints no `Compiling` line for the crate and executes the
other checkout's binary; only `-v` shows the crate as `Fresh`.

Two things cargo does make it so. A workspace crate's artifacts are
named by the crate's place in the workspace, not by the checkout, so
both checkouts look for the same files. And cargo calls an artifact
fresh when no source it read is newer than the build, reading the
source times in the checkout it runs in. A build made in one checkout
after the other's files were last written is therefore fresh for both.
A path compiled in with `env!("CARGO_MANIFEST_DIR")` — the crypto
vectors, the golden path fixture — then points into the other
checkout, which is often the first thing that shows. Touching every
source before each build hides it only until the build where the touch
is forgotten.

To build another commit without a cold target, switch the checkout
that owns one to it. git rewrites the files that differ, their new
times are newer than the build, and cargo recompiles what depends on
them and nothing else.

```sh
git switch -c <branch> <commit>       # to work on it
git switch --detach <commit>          # to read it
cd core && cargo test
```

### `cd core && cargo clean`

**Who** both · **Reference**
[A cargo target serves one checkout](#a-cargo-target-serves-one-checkout)

Empties the checkout's `core/target`. A target only grows: cargo
deletes nothing it built. A change to a profile, to `Cargo.lock` or to
the toolchain pinned in `core/rust-toolchain.toml` builds the
artifacts it touches again, under new names, beside the old ones. The
old ones stay, and cargo reuses them whenever their inputs come back,
as when the checkout is switched back to a commit with the earlier
`Cargo.lock`. Emptying it costs one cold build of whatever runs next.
`du` says what it holds.

```sh
du -sh core/target
cd core && cargo clean
```

### `cd core && cargo fmt --check`

**Who** both · **Reference** [`core/CLAUDE.md`](../core/CLAUDE.md)

Formatting over the Rust core, as a check rather than a rewrite: it
exits non-zero and prints the diff `rustfmt` would make. `cargo fmt`
without `--check` applies it. Run before clippy and before proposing a
commit, so the diff is about the change rather than about whitespace.
`cd core` is what selects the pinned toolchain: `core/rust-toolchain.toml`
names the channel and rustup reads it from the directory the command
runs in ([ADR-0010](adr/0010-toolchains-pinned-in-repo.md)).

```sh
cd core && cargo fmt --check
cd core && cargo fmt
```

### `cd core && cargo clippy --all-targets -- -D warnings`

**Who** both · **Reference** [`core/CLAUDE.md`](../core/CLAUDE.md)

Lints over every crate in the workspace, tests included, with every
warning promoted to an error: a change is not done while this is not
clean. It catches the `unwrap` a test-only habit let into a library, the
needless clone and the unused `Result`. The first run in a checkout
downloads the toolchain and the wasm target the pin names, which is the
one time it needs the network.

```sh
cd core && cargo clippy --all-targets -- -D warnings
```

### `cd core && cargo test`

**Who** both · **Reference** [`core/CLAUDE.md`](../core/CLAUDE.md)

Unit tests over every crate, natively. The crypto crate's tests read the
vector files under `core/crates/keepclone-crypto/vectors/`, so a green
run says the Rust `aead-1` agrees with the committed vectors — they are
the reference, not a fixture, and nothing regenerates them. It reaches
no network and no browser; the wasm half of the same suite is a check of
its own. What is `#[ignore]`d is not part of it — the live sync tests,
the fork's re-seal measurement, and the keystroke measurement and its
guards — and each has a row of its own below. A test that compares one
timing with another is ignored and run by its measurement's row, and
the claim it makes is held here by a test that counts work instead.

One test runs Argon2id at the settled cost of 64 MiB and takes about a
second; the rest run at a cheap cost, so a slow suite is a regression
and not the unlock repeated.

The facade's own `golden_path` suite is the other file-backed contract in
here: every walk under `core/crates/keepclone-core/fixtures/golden-path/`
— one file each: typing, sync, pictures, trash, labels, checklist — is
replayed through a real `Session` on an account of its own and asserted
step by step, and `mobile/test/support/fake_core_client.dart` answers a
shell from the same files. So this line is what keeps the shell's fake
honest — a vocabulary change that moves a reply fails here rather than
in a screen test that drew the old one. A walk is written by hand and
filled in from this line's failure, which prints what the core answered
for each step that claims otherwise.

Two more files hold the note colours. `core/crates/keepclone-core/
vectors/note_colours.json` is what Flutter 3.41's colour arithmetic
paints for 1 023 colours in both brightnesses; `colour.rs` is held
equal to it, and nothing regenerates it. `fixtures/theme.json` is what
`theme()` answers, and `mobile/test/support/theme_fixture.dart` draws
the shell's widget tests under it; when a theme value changes, this
line fails and prints the new file whole, to be pasted over it.

A test that needs a database file gets one under the temporary
directory (`TMPDIR`, `/tmp` by default), named by its suite's prefix,
the process id and a counter — `keepclone-core-…`, `keepclone-sync-…`,
`keystroke-over-a-session-…` — through the guard in
`core/crates/keepclone-storage/tests/support/temporary_database.rs`,
which removes the file, its `-wal` and its `-shm` when the test is
done, a failing one included. The one exception to the directory is
the ignored `editor_write_cost` measurement, whose tmpfs arms put their
`keepclone-sync-…` files in `/dev/shm` whatever `TMPDIR` says. On a
host without `/dev/shm`, such as macOS, those arms are skipped and
every file it makes is under `TMPDIR`. A killed run (a Ctrl-C of
`cargo test`, a `SIGKILL`, an abort) drops no guard and leaves its
files in either place, and the prefix says which suite left them;
those two are where to look when a disk fills.

For a count, a baseline or a mutation run, add `--no-fail-fast`: the
plain run stops at the first failing test binary.

A run tests what this checkout compiled only while `core/target` is
this checkout's own
([A cargo target serves one checkout](#a-cargo-target-serves-one-checkout)).

```sh
cd core && cargo test
cd core && cargo test --no-fail-fast
cd core && cargo test -p keepclone-crypto
cd core && cargo test -p keepclone-core --test golden_path
```

### `awk … core/crates/keepclone-sync/src/*.rs core/crates/keepclone-sync/src/*/*.rs`

**Who** both · **Reference**
[`core/doc/slices/sync/sync.md`](../core/doc/slices/sync/sync.md)

Asks whether the sync crate still names no record's model
([ADR-0023](adr/0023-records-route-to-their-domain.md)'s 2026-10-09
entry), which `cairn arch check` cannot see: it reads manifests, not
`.rs` files. Each line prints a hit as `file:line: text`; all three
print nothing on a clean tree. Each file is read only up to its first
`#[cfg(test)]`, because every test module in the crate is its file's
tail and a test may build a note.

```sh
# a kind named as a string, in Rust or in SQL; header.rs owns the names
awk 'FNR == 1 { t = 0 } /#\[cfg\(test\)\]/ { t = 1 } !t && FILENAME !~ /\/header\.rs$/ && /[\042\047](note|labels|devices|settings)[\042\047]/ { print FILENAME ":" FNR ": " $0 }' core/crates/keepclone-sync/src/*.rs core/crates/keepclone-sync/src/*/*.rs
# a note field or attachment read or written
awk 'FNR == 1 { t = 0 } /#\[cfg\(test\)\]/ { t = 1 } !t && FILENAME !~ /\/header\.rs$/ && /FieldWrite|\.(pinned|archived|colour|show_checkboxes|created_at|trashed_at|copy_origin)\(|AttachmentRef|rank_between|\.attachments([^_[:alnum:]]|$)/ { print FILENAME ":" FNR ": " $0 }' core/crates/keepclone-sync/src/*.rs core/crates/keepclone-sync/src/*/*.rs
# a RecordType variant named outside the type-to-document mapping
awk 'FNR == 1 { t = 0 } /#\[cfg\(test\)\]/ { t = 1 } !t && FILENAME !~ /\/(header|records|engine)\.rs$/ && /RecordType::(Note|Labels|Devices|Settings)/ { print FILENAME ":" FNR ": " $0 }' core/crates/keepclone-sync/src/*.rs core/crates/keepclone-sync/src/*/*.rs
```

The file names are matched from their `/`: `records.rs` alone, without
the slash, also matches `account_records.rs` and hides it. The third
line skips `records.rs` and `engine.rs` whole, since the mapping lives
there, so a kind named elsewhere in those two files is the gap a reader
covers. The register names cannot appear in the crate at all: they are
private to the document crate's Loro adapter, so the second line looks
for a field's read or write instead. What the sync crate asks of a note
is the document crate's (`Document::is_trashed`, `Document::rank`,
`Document::check`, `Rank::before_all`, `mark_as_copy`) and is not a hit.
The facade's reads (`CheckedWrite::note`, `read_note`, `HeldNote`) hand
a `Note`, or a read the caller names, on and are not hits; `updated_at`
is not a field either.

### `cd core && cargo run -p keepclone-document --release --example state_size`

**Who** both · **Reference**
[`state-size.md`](adr/0039-a-note-is-a-crdt-document-of-our-own/state-size.md)

How big a note gets as a CRDT document: it replays a realistic editing
history of a 20,000-character note across several devices, and prints
the body's UTF-8 length, the full snapshot, the checkpoint, the delta
stream and the delta of one keystroke and one tick, with the gate
ADR-0039 is held to. Run it when the document's encoding, its
configuration or the pinned CRDT version changes, and write the new
table into the page above; a failed gate is a decision to reopen, not a
number to update. Release, because the history is tens of thousands of
commits; the sizes do not depend on the build or the target.

```sh
cd core && cargo run -p keepclone-document --release --example state_size
```

### `cd core && cargo test --release -p keepclone-document --test show_checkboxes_cost -- --ignored --nocapture --test-threads=1`

**Who** both · **Reference**
[`core/doc/architecture/document.md`](../core/doc/architecture/document.md#showing-checkboxes-writes-in-one-batch-in-the-per-line-sequence)

What showing checkboxes costs on a long note that never showed them:
250, 1,000 and 2,000 keyless lines of 80 characters, each figure the
median of five shows from the same stored bytes. It prints and asserts
nothing, so it is `#[ignore]`d. The shape is the answer, not the
milliseconds: 2,000 lines should cost about twice 1,000, where writing
line by line costs four times. Release and `--test-threads=1` for the
reasons the `editor_write_cost` row gives; the host is shared, so note
the load beside a figure. Run it when a checklist operation's writes,
the line-attribute carrier or the pinned CRDT version changes, and put
the numbers on the page above.

```sh
cd core && cargo test --release -p keepclone-document \
    --test show_checkboxes_cost -- --ignored --nocapture \
    --test-threads=1
```

### `cd core && cargo test --release -p keepclone-document --test long_checklist_cost -- --ignored --nocapture --test-threads=1`

**Who** both · **Reference**
[`core/doc/architecture/document.md`](../core/doc/architecture/document.md#hiding-unticking-and-the-paste-write-in-one-batch-too)

What hiding checkboxes, Untick all, a paste of many lines and one read
cost on a long note: eight arms (hide in order, hide reversed, hide
with delete, Untick all, a paste into a checklist, a paste into a plain
note, one `lines()` read of a checklist, and one `newline_keys()` of it
as the yardstick that read is held to), each at 250, 1,000 and 2,000
lines of 80 characters, each figure the median of five runs from the
same stored bytes. It prints the host's load before each arm and
asserts nothing, so it is `#[ignore]`d. The shape is the answer: 2,000
lines should cost about twice 1,000, where reading the note once per
line costs four times; the hide that moves every line and the paste
into a checklist cost more, for a reason in Loro that the page above
gives. A read should cost at most one `newline_keys()` more than the
read before a change to it (the page's carrier section). The suite
holds the same claim by counting reads
(`tests/hide_untick_paste_in_one_read.rs`). Release and
`--test-threads=1` for the reasons the `editor_write_cost` row gives.
The read arms move by up to half from run to run on a shared host, so
compare several runs. Run it when one of these operations' writes, the
line-attribute carrier, its read or the pinned CRDT version changes,
and put the numbers on the page above.

```sh
cd core && cargo test --release -p keepclone-document \
    --test long_checklist_cost -- --ignored --nocapture \
    --test-threads=1
```

### `cd core && cargo test --release -p keepclone-sync --test attachments -- --ignored --nocapture`

**Who** both · **Reference**
[`core/doc/architecture/attachments.md`](../core/doc/architecture/attachments.md#the-re-seal-holds-the-pull-pages-transaction)

What a horizon copy's re-seal adds to the step that applies the forking
page, which is what a keystroke arriving during that step waits. The
test steps the forking pass by hand and prints each step's time, median
of three, for one and four pictures at 3 MiB and at the 10 MiB cap,
each beside the same fork with 64-byte pictures, on a file and in
memory. About fifteen seconds in release. It prints rather than asserts
a bound, so it is `#[ignore]`d and `--nocapture` is what makes the
numbers visible; the host is shared, so note the load beside a figure
and read a file cell with a ±30% band. Run it in release when the
fork's re-seal, the blob envelope or the storage layer changes, and
write the new numbers onto the page above; a number that has grown is a
cost to weigh, not a figure to update quietly.

```sh
cd core && cargo test --release -p keepclone-sync --test attachments \
    -- --ignored --nocapture
```

### `cd core && cargo test --release -p keepclone-sync --test editor_write_cost -- --ignored --nocapture --test-threads=1`

**Who** both · **Reference**
[`core/doc/architecture/storage.md`](../core/doc/architecture/storage.md#what-a-keystroke-waits-for)

What one editor operation costs: the whole operation on a 200-byte, a
5 KB and a 100 KB note, on a file, on tmpfs and in memory; the same
40-byte commit under each journal and synchronous pair, which is what
says the wait is per transaction rather than per byte; what emptying the
write-ahead log costs, which a pass pays and a keystroke does not; and
what a typed character costs the account. That last arm prints the
stored snapshot's growth for 200 characters typed in sequence and
scattered, as first measured; then, for four ways of typing (in
sequence, scattered, a word at a time at scattered places, typed then
backspaced), what one character adds to the stored form, the state
alone, the checkpoint a pass seals and the padded deltas, through a
device and the fake server for 2,000 characters and in a document alone
for 20,000; how much of the stored form is history and how much of that
the changes themselves cost; a day of one note as the server saw it; a
day, a month and ninety days of 2,000 characters a day typed outright;
and how many characters each pattern types before its checkpoint
reaches the server's row limit
([`sync.md`](../core/doc/architecture/sync.md#ninety-days-of-typing-keep-a-note-under-the-row-limit-and-a-list-only-just)).
Its byte figures do not depend on the host's load; the device rows move
by about 1% with the peer id a device draws. The whole run takes three
to six minutes. It prints and asserts nothing, so it is `#[ignore]`d and
`--nocapture` is what makes the numbers visible. The tmpfs arms run only
where `/dev/shm` is a directory. On a host without it, such as macOS,
each test that has them prints a `skipped …` line naming them and
every other arm runs. No other directory stands in for the tmpfs: on a
Mac the temporary directory is on the disk, and its figures would read
as tmpfs ones.

**`--test-threads=1` is not optional.** Run in parallel the cases stall
each other and every number moves by up to a factor of two — which is
how the preparation that produced these first nearly mis-attributed the
whole finding. Release, because a debug Loro is a different document
library. Run it when the storage layer, the merge on an edit or the
document encoding changes, and write the new numbers onto the page
above; the character's cost goes on `sync.md`, and is due again when the
horizon, the checkpoint rule, the padding or the CRDT version changes.

```sh
cd core && cargo test --release -p keepclone-sync \
    --test editor_write_cost -- --ignored --nocapture --test-threads=1
```

### `cd core && cargo test --release -p keepclone-core --test keystroke_over_a_session -- --ignored --nocapture --test-threads=1`

**Who** both · **Reference**
[`core/doc/architecture/application-api.md`](../core/doc/architecture/application-api.md#the-count-of-pictures-not-on-this-device-reads-the-open-note-from-the-kept-copy)

What one keystroke costs as its note stays open, driven the way the
phone drives the core: a notes list open, the note open, and per
keystroke an `Edit`, a `Note` read and a `HoldCaret`, 1,650 of them,
each figure the median of 50 keystrokes. Thirteen measurements: nine arms
through the application (twenty other notes or none, a pass or a
reopen every 400 keystrokes, a shallow start with and without the
reopen, insert and delete pairs, no caret hold, no list open); the same
keystrokes on the account alone, with and without a reopen; a note's
merge split into its steps on Loro, the kept copy opened for editing as
the store holds it; the row's export per keystroke on Loro, fresh and
shallow, over the same session after 0, 1,600 and 20,000 changes held,
each typed through the store's steps in sessions of 1,600 as words
typed and deleted again — 8 characters long, and at 20,000 also 1 and
40, since a shallow row's cost there follows the word's length — with
each row's median of its three largest windows and the worst of these
at 20,000, and whether a second device stores a note it first received
shallow (`what_the_rows_export_costs_as_the_history_held_grows`, about
3 minutes on the host, run alone on a phone by the row below); a
reopened session split into its
steps and reads on Loro, with the pieces the body text is held in, as
the row is decoded or opened for editing
([`document.md`](../core/doc/architecture/document.md#a-note-reopened-for-editing-takes-its-history-in-as-updates));
and the sync tick while typing — a `SyncPass` and a `TransferPass`
every 33 keystrokes, with one other note or twenty, on a file and in
memory, the difference between those two being the WAL checkpoint —
which prints the passes, the record pass's ending and longest step, the
first keystroke after them and the note rows they decode, ticks 1-5
against 44-48; the same tick and a steady keystroke with 1, 20 and 100
closed notes, with the note rows each decodes; what the end of a pass
adds to the keystroke behind it, at 1, 20 and 100 closed notes on a
file — the ending step, the log emptied apart by a second connection
just before it, and the log's restart as one small write right after
the pass against the same write between ticks — and in memory
([`storage.md`](../core/doc/architecture/storage.md#what-a-keystroke-waits-for));
a view at 1,000 and 10,000 notes, with and without a picture
owed — the first `Start` over an emptied note index and the `OpenView`
after it, as the app sends them, on a database of their own; then the
first `OpenView` with no `Start` before it (which fills the index), the
second, a `Status`, a `SetPinned` on a closed note, a steady `Edit` and
a `SyncPass` with the note open, five each
([`application-api.md`](../core/doc/architecture/application-api.md#what-a-reprojection-costs));
what a command waits behind a transfer pass that uploads a picture, at
1,000 and 10,000 notes — the whole pass, calls included, against its
first and its longest step
([`application-api.md`](../core/doc/architecture/application-api.md#a-tick-reads-the-open-note-from-the-kept-copy));
what a command waits behind a record pass on a first sync of 1,000 and
10,000 notes, with two views open and with none — the whole pass
against its longest step, and the steps it took; what a command waits
behind a passphrase change — the step between its two calls, where the
Argon2id work runs, setting the first passphrase, replacing one and
removing one
([`application-api.md`](../core/doc/architecture/application-api.md#what-a-passphrases-stretch-holds));
what a command waits behind a record pass that pushes 500 and 1,000
notes written offline, one open, on a file and in memory — the whole
pass, its longest step, the steps it took and the longest step of each
kind: a piece of the seal, the step sending the push, the step taking
its ack, a piece of the compaction
(`what_a_command_waits_behind_a_push_of_owed_notes`;
[`application-api.md`](../core/doc/architecture/application-api.md#a-tick-reads-the-open-note-from-the-kept-copy));
one note merged from 300 pulled rows beside the same text typed
here, its first view and its second; and the resident memory 10,000
`HoldCaret`s on one open note add, beside the same holds each resolved
at once
([`application-api.md`](../core/doc/architecture/application-api.md#the-editor-session)).
They print rather than assert, so they are `#[ignore]`d.

So are the file's three guards, which assert only when this row runs
them. Each compares one timing with another, and a loaded host can
push that ratio past its bound with the code unchanged, so none is in
the plain `cargo test`. There a test that counts work rather than
time holds what each guard stands for:

| Guard | Bound | Held in `cargo test` by |
| --- | --- | --- |
| a note reopened every 400 keystrokes against one never closed | 1.3x | `keepclone-document`'s `reopened_for_editing.rs` |
| the count after keystroke 1,600 against the first | 2x | `application_index.rs`, `a_steady_keystroke_decodes_no_note_row` |
| ticks 44-48 against ticks 1-5 | 2x | `account_sync.rs`, `a_tick_decodes_an_open_note_many_devices_wrote_not_at_all`; `application_sync.rs`, `a_tick_that_moves_nothing_decodes_the_open_note_not_at_all`; `application_index.rs`, `a_tick_that_moves_nothing_decodes_no_note_row_once_filled` |

A guard that fails here is read beside the load (`uptime`): run it
again at a lower load before calling it a regression.

Release and `--test-threads=1`, for the reasons the row above gives;
the host is shared, so read a cell with a ±30% band and the slope over
the whole session rather than one cell. Run it when the status path,
the kept copy, the note index, the sync pass, the transfer, the document
encoding, how a note is opened or what the editor session keeps
changes, and put the numbers where the page above keeps them.

```sh
cd core && cargo test --release -p keepclone-core \
    --test keystroke_over_a_session -- --ignored --nocapture \
    --test-threads=1
```

### `cd core && cargo ndk -t arm64-v8a test --release -p keepclone-core --test keystroke_over_a_session --no-run`

**Who** both · **Reference**
[`core/doc/architecture/application-api.md`](../core/doc/architecture/application-api.md#what-a-reprojection-costs)

The row above on a phone: the same test file, built for Android and run
over `adb`, one measurement at a time. It is how a figure measured on
the host is checked on the device it is about, as `T094` checked a
view at 1,000 and 10,000 notes. `arm64-v8a` and `aarch64-linux-android`
are the phone's; `x86_64` and `x86_64-linux-android` the emulator's,
which runs the same lines and proves the spelling, but measures the
host's CPU rather than a phone's. Its figures move with the host's
load: at a load average near 30, a first view of 1,000 notes took 2 s,
ten times what `T094`'s emulator run gave.

`cargo ndk` needs `ANDROID_NDK_HOME` set in your shell to the NDK
Flutter builds with, the one `flutter.ndkVersion` names, as the
`cargo ndk` row below says.

**`cargo ndk` does not say where the binary is.** A plain
`cargo test --no-run` names it in an `Executable` line; through
`cargo ndk` that line does not appear. The binary is
`target/<triple>/release/deps/keystroke_over_a_session-<hash>`, and the
`ls -t` line lists the newest first: that one, without `.d`, is the
build just made. The hash differs per triple.

`TMPDIR` is where the test puts its database files, and
`/data/local/tmp` is a directory the `adb` shell can write. Each arm
removes its own file when it ends, so a run leaves only the binary,
which the last line removes. `--ignored`, `--exact` and the test's name
pick one measurement; `--test-threads=1` for the reason the row above
gives.

```sh
cd core && cargo ndk -t arm64-v8a test --release -p keepclone-core \
    --test keystroke_over_a_session --no-run
ls -t target/aarch64-linux-android/release/deps/keystroke_over_a_session-*
adb -s <serial> push \
    target/aarch64-linux-android/release/deps/keystroke_over_a_session-<hash> \
    /data/local/tmp/keystroke_over_a_session
adb -s <serial> shell chmod 755 /data/local/tmp/keystroke_over_a_session
adb -s <serial> shell env TMPDIR=/data/local/tmp \
    /data/local/tmp/keystroke_over_a_session what_a_view_costs_at_scale \
    --ignored --exact --nocapture --test-threads=1
adb -s <serial> shell rm /data/local/tmp/keystroke_over_a_session
```

### `cd core && wasm-pack build bindings/wasm --release --target web`

**Who** both · **Reference** [`core/CLAUDE.md`](../core/CLAUDE.md)

The core compiled for the browser: the wasm-bindgen binding crate, its
SQLite compiled in, as an ES module under `core/bindings/wasm/pkg/`
(ignored). It is the build the browser check below loads, and the one
line that proves the workspace still compiles for
`wasm32-unknown-unknown` — the native `cargo` lines never see the
target-gated half of the storage crate, nor whether `getrandom` still
has its JavaScript backend chosen in `core/.cargo/config.toml`.

`wasm-pack` is 0.15.0, installed outside the repository with
`cargo install wasm-pack --version 0.15.0 --locked`; what it pins is
not itself but the `wasm-bindgen` CLI, which it fetches at the version
`core/Cargo.lock` names ([ADR-0010](adr/0010-toolchains-pinned-in-repo.md)).
`cd core` is what makes it read `rust-toolchain.toml` and
`.cargo/config.toml`. The second and third lines are the faster
questions — does it compile, is it clean — without the JavaScript glue.

**It needs a system `clang` that can target wasm32** — the SQLite C is
compiled by `sqlite-wasm-rs` through `cc`, and no Rust pin carries a C
compiler. Ubuntu's clang 14 does, once `.cargo/config.toml` asks it for
the C23 dialect the crate's shim uses (`CFLAGS_wasm32_unknown_unknown`);
a build failing on `[[noreturn]]` is that line missing or a clang older
than 14.

```sh
cd core && wasm-pack build bindings/wasm --release --target web
cd core && cargo build --target wasm32-unknown-unknown -p keepclone-wasm
cd core && cargo clippy --target wasm32-unknown-unknown \
    -p keepclone-wasm -- -D warnings
```

### `cd core && wasm-pack test --node crates/keepclone-document --test text_changes`

**Who** both · **Reference**
[`core/doc/architecture/document.md`](../core/doc/architecture/document.md)

Does the note document, built for the browser, count an edit's
offsets in Unicode scalars? It runs `tests/text_changes.rs` on
`wasm32-unknown-unknown` under Node, through `wasm-bindgen-test`. The
answer is decided by which of Loro's features that build turns on, and
no native line sees it (the trap "Loro's cursor positions and text
deltas count events, not characters"). A pass prints `running N
tests`, N above zero, and `test result: ok`.

**A run that prints `no tests to run!` exits 0 and has tested
nothing.** On wasm32 only a `#[wasm_bindgen_test]` runs, and the file
turns its `#[test]`s into those with one `use`. That is also why the
line names `--test text_changes`: the crate's other test files are
native-only, and the run would print that line for each of them.

It needs no browser, no `clang` and no network once
`wasm-bindgen-test` and the runner are fetched. `wasm-pack` fetches the
runner with the `wasm-bindgen` CLI, at the version `core/Cargo.lock`
names; `wasm-bindgen-test` is pinned exactly in the document crate's
`Cargo.toml` and moves with every `wasm-bindgen` bump. `wasm-pack`
starts `cargo` inside the crate's directory; it still reads `core/`'s
`rust-toolchain.toml` and `.cargo/config.toml`, which both lie above
it. The second line asks which of loro-internal's features the browser
build turns on; `wasm` among them is the break the trap is about.

```sh
cd core && wasm-pack test --node crates/keepclone-document --test text_changes
cd core && cargo tree --target wasm32-unknown-unknown -p keepclone-wasm \
    -e features -i loro-internal
```

### `node core/bindings/wasm/check/check.mjs --browser <firefox|chromium>`

**Who** both · **Reference**
[`core/bindings/wasm/check/check.mjs`](../core/bindings/wasm/check/check.mjs)

The core in a real browser worker, headless: serves the wasm build, the
check page and the vectors with the cross-origin isolation pair
(`ISOLATION_HEADERS` in the script, the two
[`deployment.md`](architecture/deployment.md) names), launches the
browser on a throwaway profile,
and waits for the page to post one result. That result says whether the
page was cross-origin isolated, which VFS SQLite opened on, that the
database file, read back, went from empty to the schema version the
build knows and a fresh worker found it there, that a row written by
one worker was read back by a fresh one after the first was
terminated, that every vector file passed through the wasm binding, and
how long the settled-cost unlock took inside the worker. It prints the
result as YAML and exits 0 only when every field passed; a timeout
prints what arrived and exits 1, so the output names the step that
died.

It needs the wasm build above to have run. Firefox is the system one;
Chromium is the build Playwright fetches (the row below), found under
`~/.cache/ms-playwright/` unless `--executable` says otherwise. Safari
is not run here. It reaches no stack and no network beyond `127.0.0.1`.

```sh
node core/bindings/wasm/check/check.mjs --browser firefox
node core/bindings/wasm/check/check.mjs --browser chromium
node core/bindings/wasm/check/check.mjs --browser chromium \
    --executable /path/to/chrome
```

### `npx playwright@1.63.0 install chromium`

**Who** both · **Reference**
[`core/bindings/wasm/check/check.mjs`](../core/bindings/wasm/check/check.mjs)

Fetches a Chromium the browser check can drive, into
`~/.cache/ms-playwright/`, and nothing else: Playwright is not the
driver, `chrome --headless` needs none. The version is typed because
it is the pin — each Playwright release names one Chromium build, and
1.63.0 names 1243, Chrome for Testing 153.0.8010.12. Bump both here
and in the result of the task that did it. Needs the network once.

```sh
npx playwright@1.63.0 install chromium
```

The document playground's driver drives that same Chromium through
`playwright-core` 1.63.0, pinned exactly in
`core/playground/driver/package.json`; a bump moves both.

### `cd core && wasm-pack build playground --release --target web --out-dir www/pkg`

**Who** both · **Reference**
[`core/doc/architecture/playground.md`](../core/doc/architecture/playground.md)

The note document compiled into the playground: two sessions of the
crate in a page, for reviewing its editing by hand or headless. Output
goes to `core/playground/www/pkg/` (ignored). Run it after any change to
`keepclone-document` or `core/playground/src/` that the page should
show; the native `cargo` lines already build and lint the crate, since
it is a workspace member. It needs neither `clang` nor `wasm-opt`: the
document crate has no C, and the playground's release profile skips the
optimiser.

```sh
(cd core && wasm-pack build playground --release --target web --out-dir www/pkg)
```

### `python3 -m http.server 8765 --bind 127.0.0.1 --directory core/playground/www`

**Who** both · **Reference**
[`core/doc/architecture/playground.md`](../core/doc/architecture/playground.md)

Serves the playground at `http://127.0.0.1:8765/`, on the loopback
only. A module script and its wasm do not load from `file://`, so the
page needs a server, and it needs no headers: nothing in it uses
`SharedArrayBuffer` or OPFS. It serves whatever the build above last
wrote; reload the page after a rebuild.

```sh
python3 -m http.server 8765 --bind 127.0.0.1 --directory core/playground/www
```

### `node core/playground/driver/scenarios.mjs http://127.0.0.1:8765/`

**Who** both · **Reference**
[`core/playground/driver/scenarios.mjs`](../core/playground/driver/scenarios.mjs)

Runs the maintainer's scenarios against the served page, headless,
through its keyboard, mouse and handle drags: the Keep merge experiment,
Bug 6, a nesting drop against a drag, a nested row dragged alone, the X
on a parent and its undo, renumbering, Enter Enter Backspace, a return
inside a heading, an empty line above a heading, forward delete at a
row's end, a return at a parent's end, and the first item typed on two
devices. It prints each one's observation with PASS or FAIL and exits 0
only when all passed and the page logged no error. A pass is a review
aid, not a test; the claims are the crate's named tests. `npm ci`
installs the pinned `playwright-core` once; the Chromium is the row
above's unless `--executable` names another.

```sh
(cd core/playground/driver && npm ci)
node core/playground/driver/scenarios.mjs http://127.0.0.1:8765/
node core/playground/driver/scenarios.mjs http://127.0.0.1:8765/ --only bug-6
```

### `cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked`

**Who** both · **Reference** [`core/CLAUDE.md`](../core/CLAUDE.md)

Installs the generator for the Flutter binding, outside the repository,
at the one version that works: `flutter_rust_bridge` has to be the same
version on three sides — the generator, the `flutter_rust_bridge` crate
in `core/bindings/flutter/Cargo.toml` and the `flutter_rust_bridge` pub
package in `mobile/packages/keepclone_core/pubspec.yaml` — and the
library refuses to start when the Dart and Rust halves disagree
([ADR-0010](adr/0010-toolchains-pinned-in-repo.md)). Both manifests pin
`2.13.0` exactly, so this line types it too; a bump changes all three
in one commit and regenerates. The Dart package ties the number to the
Flutter pin through its SDK constraint (2.13.0 needs Dart `>=3.9.2`),
so a bump here follows a bump of `mobile/.fvmrc`, never precedes it.
Needs the network once. Not needed to build or test the core: the
generated code on both sides is committed, and only regenerating needs
the tool.

```sh
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
flutter_rust_bridge_codegen --version
```

### `cd mobile/packages/keepclone_core && flutter_rust_bridge_codegen generate`

**Who** both · **Reference**
[`mobile/packages/keepclone_core/flutter_rust_bridge.yaml`](../mobile/packages/keepclone_core/flutter_rust_bridge.yaml)

Regenerates both halves of the Flutter binding from
`core/bindings/flutter/src/api.rs`: `frb_generated.rs` beside it and
`lib/src/rust/` in the Dart package. The config file beside the package
says where each is; the command is run from the package because that
is where the generator looks for it. Run after any edit to `api.rs`
or to `keepclone-core`'s `application/messages.rs` (a doc comment
counts), and commit what it wrote — the output is tracked, so
`cargo test` needs no generator installed and the done gate can ask
whether regenerating changes anything. It asks by hashing the
generated files from the repository root before and after a second
run: the two outputs match when nothing moved. `git status` cannot
answer it while the task's own regeneration is still uncommitted.

```sh
cd mobile/packages/keepclone_core && flutter_rust_bridge_codegen generate
find core/bindings/flutter/src/frb_generated.rs \
  mobile/packages/keepclone_core/lib/src/rust -type f -exec md5sum {} +
```

The generator formats what it writes on both sides itself: a bare
`rustfmt`, which `core/rustfmt.toml` holds to the crates' 2024 style
edition so that `cargo fmt --check` agrees with it, and `dart format`
through `fvm`, which it finds by walking up to `mobile/.fvmrc` — it
needs no `dart` on the `PATH`. On its first run it also installs
`cargo-expand` for itself and runs `fvm install`, which is why that run
takes minutes and needs the network; later runs take seconds. It also
strips the trailing newline from `mobile/.fvmrc`, which is committed
without one so this row stays a no-op.

`rust_input` names two prefixes: `crate::api` and the command vocabulary
in `keepclone-core`, **spelled with the dash the package has** — the
first segment goes verbatim to `cargo expand -p`. The vocabulary's Dart
lands in `lib/src/rust/third_party/`, freezed's output beside it, and
`core/bindings/flutter/src/third_party/` carries the attribute stubs
that keep those enums from becoming opaque handles.
`core/doc/architecture/bindings.md` has each of those as a trap, with
the `CoreStorage` handle's `Mutex` and the error types' plain `kind`.

### `cd mobile/packages/keepclone_core && flutter_rust_bridge_codegen generate 2>&1 | grep 'randomly pick one' | …`

**Who** both · **Reference**
[`core/doc/architecture/bindings.md`](../core/doc/architecture/bindings.md)

Asks whether the generator bound any Dart type to an arbitrary one of
two Rust definitions. It keys types on the **bare name** across every
crate it scanned, and on a tie it picks one and says so at `INFO` — so
two types called `HeldRow` in one crate is a silent wrong answer, not an
error. Run it after any change to `api.rs`, to `keepclone-core`'s public
surface, or to `rust_input`:

```sh
cd mobile/packages/keepclone_core && flutter_rust_bridge_codegen generate 2>&1 \
  | grep 'randomly pick one' \
  | perl -ne 'my ($k) = /\(key="([^"]+)"/; my %n; $n{$1} = 1 while /"name":"([^"]+)"/g; print "$k\n" if keys %n > 1'
# prints nothing; every name it prints is a type bound to the wrong definition
```

It does not ask for zero collisions. Four names — `Account`,
`Enrolment`, `Storage`, `SecureStore` — are reported because one item is
reached by two `pub use` paths, where either choice is the same item;
the perl line is what tells those from a real one, by asking whether the
two objects carry different namespaced names.

### `cd core && cargo build -p keepclone-flutter`

**Who** both · **Reference** [`core/CLAUDE.md`](../core/CLAUDE.md)

Builds the Flutter binding for the host into
`core/target/debug/libkeepclone_flutter.so`, which is what the Dart
package's test loads. It is the fast answer to "does `api.rs` still
compile against the facade" and the step before the package's test;
`cargo clippy --all-targets` covers the same crate for lints. It builds
for the host only: the Android cross build is `cargo ndk`'s row below,
and it is the one that compiles the crate's `cfg(target_os =
"android")` half.

```sh
cd core && cargo build -p keepclone-flutter
```

### `cd mobile/packages/keepclone_core && fvm flutter test`

**Who** both · **Reference**
[`mobile/packages/keepclone_core/test/crypto_vectors_test.dart`](../mobile/packages/keepclone_core/test/crypto_vectors_test.dart)

The core through the Flutter binding, on the host: the test opens the
library `cargo build -p keepclone-flutter` produced — through
`ExternalLibrary.open`, at `core/target/debug/libkeepclone_flutter.so`
unless `KEEPCLONE_CORE_LIB` names another file — and drives every
vector file under `core/crates/keepclone-crypto/vectors/` through the
generated Dart, the keyring unlock among them, then opens a database
in a temporary file, migrates and reads a row back. A green run says the
Dart side of the bridge agrees with the Dart reference, byte for byte.
It fails, not skips, when the library is not built.

`fvm` works from the package directory because fvm 4 walks up to
`mobile/.fvmrc`; the same three lines analyze and format the package,
which `cd mobile && fvm flutter analyze` does not reach, since a
package is its own pub root.

```sh
cd core && cargo build -p keepclone-flutter
cd mobile/packages/keepclone_core && fvm flutter test
cd mobile/packages/keepclone_core && fvm flutter analyze
cd mobile/packages/keepclone_core && fvm dart format .
```

### `cd mobile && fvm install`

**Who** both · **Reference**
[`mobile/doc/architecture/android-build.md`](../mobile/doc/architecture/android-build.md)

Fetches the Flutter that `mobile/.fvmrc` names, once per version, and
needs the network for that one run; when it is already there it says
so. Either way it rewrites fvm's own files under `mobile/.fvm/`, which
are ignored, and no tracked file. A fresh machine runs it before any other `fvm`
line. A bump of the pin is a hand edit of `.fvmrc`, committed without
a trailing newline (the generator's row says why), then this line,
then the list under "A bump of the Flutter pin builds clean and can
still break the app" on the reference page: most of what a bump breaks
still builds without an error.

```sh
cd mobile && fvm install
```

### `cd mobile && fvm flutter pub get`

**Who** both · **Reference** [`mobile/CLAUDE.md`](../mobile/CLAUDE.md)

Resolves the shell's packages. In a fresh worktree run it first:
`fvm dart format .` before it warns once per file that it cannot
resolve `flutter_lints`, and still exits 0.

```sh
cd mobile && fvm flutter pub get
```

### `cd mobile && fvm flutter analyze`

**Who** both · **Reference** [`mobile/CLAUDE.md`](../mobile/CLAUDE.md)

Static analysis over the Android shell, and a gate rather than an
opinion: a change is not done while this is not clean. It does not reach
`mobile/packages/keepclone_core`, which is its own pub root and has the
three lines above.

```sh
cd mobile && fvm flutter analyze
```

### `cd mobile && fvm flutter test`

**Who** both · **Reference** [`mobile/CLAUDE.md`](../mobile/CLAUDE.md)

The shell's unit and widget tests. It collects `mobile/test` and only
that, and **it passes with no core library built** — a fresh checkout
runs it before anything has been cross-compiled, so what the core would
answer is injected rather than loaded. The check that does need the
library is the next row.

```sh
cd mobile && fvm flutter test
```

### `cd mobile && fvm flutter test tool/measure`

**Who** both · **Reference**
[`mobile/doc/slices/core/core.md`](../mobile/doc/slices/core/core.md)

The shell's side of the bridge against the real core, on the host and
with no device: it opens
`core/target/debug/libkeepclone_flutter.so` by path —
`KEEPCLONE_CORE_LIB` names another file — and drives the seam in
`mobile/lib/core/` through it. It fails, not skips, when anything it
needs is missing, which is why it is a test root of its own and out of
the default suite's reach.

It is what a `linux/` desktop runner would otherwise have been for, and
it costs nineteen generated files fewer.

`core_version_test.dart` — the version, and the app's colours held equal
to the theme fixture the widget tests draw under — needs the library
and nothing else, and so does
`start_over_test.dart`: a start refused over a file SQLite cannot read,
the start over, and a start that settles where the kept entries say —
the one check that the secret store's Dart callbacks answer while the
start over's pool job waits. It leaves its core running, so it is a file
of its own (`fvm flutter test tool/measure/start_over_test.dart`).
`core_bridge_test.dart` needs **a running backend and the second device's
binary** as well, and is the only check that drives the whole slice:
enrol, a windowed list, a note opened, two hundred keystrokes, a burst
of a thousand unawaited edits that must spell back in the order they
were sent (`core/doc/architecture/bindings.md`), a pass, and another
device's edit landing in the open note; and, on an account of its own,
keystrokes answered while an 8 MiB picture uploads, beside the time the
upload took from `Accepted` to its `PassFinished`; and, on another,
keystrokes answered while a record pass pushes 500 notes, beside the
pass's own time. `KEEPCLONE_SERVER_URL`
names the backend (`http://localhost:8080` by default, the machine-wide
stack) and `KEEPCLONE_SECOND_DEVICE` the binary of the row below.

**Quote no number from a debug library.** It prints what a keystroke
and the burst cost and names the build it measured, so a number taken
from the debug line is visibly a debug number.

```sh
cd core && cargo build -p keepclone-flutter
cd mobile && fvm flutter test tool/measure                  # the version, and start over

cd core && cargo build --release -p keepclone-flutter --lib --examples
cd mobile && KEEPCLONE_CORE_LIB=../core/target/release/libkeepclone_flutter.so \
  fvm flutter test tool/measure                             # the whole slice
```

### `cd core && cargo build --release -p keepclone-flutter --lib --examples`

**Who** both · **Reference**
[`core/doc/slices/bindings-flutter/bindings-flutter.md`](../core/doc/slices/bindings-flutter/bindings-flutter.md)

Builds device B for the row above, at
`core/target/release/examples/second_device`, and the release library
the row above loads, at `core/target/release/libkeepclone_flutter.so`.
`start()` holds one session per process, so the Dart side of the
bridge cannot be two devices; this is the other one, over the same
`Session` and the same command vocabulary. It enrols on the account it
is given, opens a note by its id or its title, types and pushes.

**`--lib` is what writes the library.** With `--examples` alone, cargo
compiles the library under `target/release/deps/` for the example to
link, but leaves `target/release/libkeepclone_flutter.so` as an earlier
build wrote it. The test then runs device B on the change and the
bridge on the old core, and an older library can stop frb's decoder
with a panic.

Everything it needs comes from the environment rather than from
arguments, because all of it but the note is a secret and an argument
list is readable from every process on the machine. The note is named
by exactly one of two variables: `KEEPCLONE_NOTE_ID`, which the
measurement passes, or `KEEPCLONE_NOTE_TITLE`, which a person passes,
since the app shows no note id.

**`cd core && cargo test` runs its steps; it does not run the
backend.** The steps are
`core/bindings/flutter/examples/second_device/script.rs`, and the
crate's `tests/second_device.rs` runs them against the engine's fake
server, once with the note named by id and once by title. So a change
to a reply the steps read fails `cargo test`, not only the
measurement. The fake is the backend's wire kept in memory, not the
backend: what a live server answers is still shown only by the
measurement and by the steps below.

```sh
cd core && cargo build --release -p keepclone-flutter --lib --examples
```

**By hand: another device's edit landing in the app on the emulator.**
For a device check that needs a change made on another device when no
second phone is free. Each value comes from a screen of the app.

1. Bring up [a stack of your own](#web_portport-backend_portport-docker-compose--p-project-up---build--d)
   on, say, `BACKEND_PORT=8091`, and put the app on the emulator
   against it as
   [the emulator row](#the-shell-on-the-emulator-against-the-packed-release-library)
   does, with `http://10.0.2.2:8091` as the server address.
2. Add a note whose title no other note in the Notes list has, and go
   back to the list.
3. Tap the Sync status icon in the list's top bar. Wait until the Sync
   screen reads "Everything is synced". The program is a new device:
   it holds only what its first pull brings from the server, so a note
   still on the phone alone is not there to find, and the run stops
   with `no note in the Notes list is titled …`.
4. Open the drawer, then Account > Devices and keys > "Create a key for
   a new device". The dialog "Key for your new device" shows three
   lines. `API key:` is `KEEPCLONE_API_KEY` and `Recovery code:` is
   `KEEPCLONE_SECRET`. `Server:` is the address as the emulator spells
   it; the program runs on the host, so `KEEPCLONE_SERVER_URL` is
   `http://localhost:8091`. In the dialog's font `0` and `O`, `l` and
   `1` look alike; on the emulator,
   `adb -s <serial> exec-out uiautomator dump /dev/tty` prints the
   screen as XML, the three lines among it as text. The key is not
   shown again; "I have saved this" closes the dialog.
5. Open the note, and leave it open.
6. Run the program on the host, from the repository root:

   ```sh
   KEEPCLONE_SERVER_URL=http://localhost:8091 KEEPCLONE_API_KEY=… \
   KEEPCLONE_SECRET=… KEEPCLONE_NOTE_TITLE='<the title>' \
   KEEPCLONE_TEXT='hello ' KEEPCLONE_DATABASE=$(mktemp -u) \
     core/target/release/examples/second_device
   ```

   It prints
   `device B typed and pushed: Record { outcome: Completed }`.
7. Within a few seconds the open editor shows `hello ` at the start of
   the note's body: a body `milk` reads `hello milk`. The text goes in
   as given, so without the quoted space it reads `hellomilk`.

A title that no note of the Notes list carries, or that several carry,
stops the run with a sentence saying which. A run that set both
`KEEPCLONE_NOTE_ID` and `KEEPCLONE_NOTE_TITLE`, or neither, stops
before it reaches the server. Every other run joins one more device to
the account, one that stopped at the title too: Account > Devices and
keys lists each as "Unnamed device", and Remove takes it off.

### `grep -rn "^import 'package:keepclone_core" mobile/lib | wc -l`

**Who** both · **Reference**
[`mobile/doc/slices/core/core.md`](../mobile/doc/slices/core/core.md)

Asks the half of the `core` slice's rule that `cairn arch check` cannot
see. The check builds each registry's `package:` prefixes from that
registry's own source roots, and `mobile/packages/keepclone_core/lib`
belongs to the **core's** registry — so an import of that package from
`mobile/lib` resolves to nothing and no rule can bite on it.

```sh
grep -rn "^import 'package:keepclone_core" mobile/lib | wc -l        # 1
grep -rn "^import 'package:keepclone_core" mobile/test mobile/tool | wc -l  # 0
grep -rln "revealSecret\|secretFromText" mobile/lib | wc -l          # 1
```

The first is `mobile/lib/core/core_bindings.dart`, which re-exports the
generated value classes so that a screen speaks the core's vocabulary
without a second set of models. The third is
`mobile/lib/core/core_secrets.dart`: a secret crosses in two named
places and the count is what a reviewer greps for.

### `cd mobile && fvm dart format .`

**Who** both · **Reference** [`mobile/CLAUDE.md`](../mobile/CLAUDE.md)

Formats the shell. `--output=none --set-exit-if-changed` is the same
question as a check rather than a fix, which is the form a done gate
uses.

```sh
cd mobile && fvm dart format .
cd mobile && fvm dart format --output=none --set-exit-if-changed .
```

### `cargo install cargo-ndk --version 4.1.2 --locked`

**Who** both · **Reference** [`core/CLAUDE.md`](../core/CLAUDE.md)

Installs the cross-compilation driver for Android, outside the
repository, at the version the phone build was proven with
([ADR-0010](adr/0010-toolchains-pinned-in-repo.md)). It is what puts the
NDK's clang, linker and `CMAKE_TOOLCHAIN_FILE` in front of cargo for one
ABI at a time; without it a `--target aarch64-linux-android` build stops
in `libsqlite3-sys`'s build script, because `rusqlite` is `bundled` and
SQLite's C is compiled per ABI whatever else the build does. Needs the
network once. Not needed to build or test the core for the host.

```sh
cargo install cargo-ndk --version 4.1.2 --locked
cargo ndk --version
```

### `cd core && cargo ndk -t arm64-v8a -t x86_64 -o <jniLibs> build --release -p keepclone-flutter`

**Who** both · **Reference**
[`core/doc/architecture/bindings.md`](../core/doc/architecture/bindings.md)

Cross-builds the Flutter binding for the shipped ABIs and copies each
`.so` into the app's `jniLibs/`, which Gradle packs and nothing else
generates. `armeabi-v7a` is measured but not shipped. `cargo ndk` needs
`ANDROID_NDK_HOME` set in your shell to the NDK Flutter builds with (the
one under `$ANDROID_HOME/ndk/` that `flutter.ndkVersion` names) rather
than letting it take the highest one it finds under the SDK, so the
build does not move when another NDK is installed beside it.

**`jniLibs/` is stale until this is run.** Gradle does not drive cargo,
so a Rust change that has not been through this line is simply not in
the APK — and the app will run happily on the previous `.so`. A Rust
edit costs about 11 s to reach the device and restarts the app; Flutter's
hot reload is Dart-only.

```sh
cd core && cargo ndk -t arm64-v8a -t x86_64 \
    -o ../mobile/android/app/src/main/jniLibs \
    build --release -p keepclone-flutter
file ../mobile/android/app/src/main/jniLibs/arm64-v8a/libkeepclone_flutter.so
```

### `cd core && cargo ndk -t x86_64 clippy -p keepclone-flutter -- -D warnings`

**Who** both · **Reference**
[`core/doc/architecture/bindings.md`](../core/doc/architecture/bindings.md)

Lints the half of the binding crate the host never compiles.
`core/bindings/flutter/src/android.rs` is behind
`#[cfg(target_os = "android")]`, so `cargo clippy --all-targets` walks
past it and `cargo fmt` does not format it: a warning in it survives
every host line and surfaces only in a cross build. `cargo ndk` takes a
cargo subcommand, so one ABI is enough to put the Android `cfg` in front
of clippy. It reads the same `ANDROID_NDK_HOME` as the row above.

```sh
cd core && cargo ndk -t x86_64 clippy -p keepclone-flutter -- -D warnings
```

### `cd mobile && fvm flutter build apk --release`

**Who** both · **Reference**
[`mobile/doc/architecture/android-build.md`](../mobile/doc/architecture/android-build.md)

Builds the release APK, packing whatever is in `jniLibs/` at that
moment — run the `cargo ndk` row first or the APK carries the previous
library. **The release build is the one that proves anything**: a debug
core library is ten times slower and nineteen times larger, and the
debug manifest declares permissions the release one does not.

**The app's `ndk { abiFilters }` decides which ABIs the APK carries,**
and only because `disable-abi-filtering` in
`mobile/android/gradle.properties` keeps Flutter's plugin from adding
`armeabi-v7a`, `arm64-v8a` and `x86_64` to every build type, which
Gradle would union with the app's two. Without it a plugin's own
native build — `jni`'s — ships an `armeabi-v7a` slice with no engine
and no core, which installs on a 32-bit-only phone and crashes at start.
`--target-platform` stays: without it Flutter still compiles
`libapp.so` for `armeabi-v7a`, only for the filter to drop it. The
`unzip` line should list `arm64-v8a/` and `x86_64/` only, each with
`libapp.so`, `libflutter.so` and `libkeepclone_flutter.so`.

`aapt dump permissions` answers what the *merged* manifest declares,
which is the only form of the question worth asking; reading
`AndroidManifest.xml` in the source tree answers a different one.

The two `logcat` tags are the two halves of the app: `keepclone` is
`MainActivity.kt`'s, and `flutter` carries every line the shell's
loggers write (`mobile/doc/slices/app/app.md`). The core writes to
neither itself: its lines arrive as events and the shell writes them
under the logger `core`, so they are in `flutter` too, and in the log
a person shares from Settings → App log (`mobile/doc/architecture/log.md`).

```sh
cd mobile && fvm flutter build apk --release \
  --target-platform android-arm64,android-x64
unzip -Z1 build/app/outputs/flutter-apk/app-release.apk 'lib/*'
$ANDROID_HOME/build-tools/35.0.0/aapt dump permissions \
  build/app/outputs/flutter-apk/app-release.apk
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb logcat -d -s keepclone:*
adb logcat -d -s flutter:*
```

### `cd mobile && fvm flutter build apk --debug`

**Who** both · **Reference**
[`mobile/tool/golden_path_check.py`](../mobile/tool/golden_path_check.py),
[`mobile/doc/architecture/android-build.md`](../mobile/doc/architecture/android-build.md)

The APK a device walk installs: the golden path, and a task's device
steps that check what the app does. It is the build whose private files
`run-as` can read, which is how the golden path reads the core's SQLite
file: `run-as` works only on a debuggable app. It proves nothing about
speed, size or the shipped manifest; that is the release row's.

**The core in it is the release library.** Gradle packs whatever
`jniLibs/` holds, for a debug build as for a release one, and the
`cargo ndk` row writes it there with `--release`. What is debug is the
Dart, a kernel blob in `assets/` with no `libapp.so`, and the manifest's
debuggable flag, which `aapt dump badging` prints as
`application-debuggable`. Gradle strips the library's symbols, so the
packed file is smaller than the one in `jniLibs/`. The release build is
signed with the same debug key, so `install -r` puts either over the
other and the app keeps its account. **It does not go back:** a core
opening the database migrates it to its own version, an older core
refuses a file ahead of it (`StorageError::SchemaAhead`), and an older
APK installed afterwards stops at launch on
`a start was refused: CoreUnavailable(schemaAhead: the database is at
schema version N, this build knows M)` and shows "The notes on this
phone were saved by a newer version of keepclone. Install that version
again to open them." Installing the newer APK again brings the account
back.

**`jniLibs/` belongs to the checkout.** `mobile/.gitignore` ignores it,
so a new worktree has none, and an older checkout holds whatever its own
last `cargo ndk` run wrote. Run that row in the same checkout first, and
again after every change under `core/`: this build neither runs it nor
sees whether it ran. The `ls` line says when the library was written.
The `unzip` line says whether one was packed: `arm64-v8a/` and
`x86_64/` each list `libflutter.so`, `libdartjni.so` and
`libkeepclone_flutter.so`, and `arm64-v8a/` also the debug engine's
`libVkLayer_khronos_validation.so`.

**A library older than the bindings does not always show.** Each half
of the binding holds a content hash, and when the two differ the app
stops at launch with
`Content hash on Dart side (…) is different from Rust side (…)`, which
the `logcat` line finds. Not every regeneration moves the hash: it
stayed the same when `Reply::Edited` gained a field (`9b6f86b7`), so a
library older than that change passes the check.

`--target-platform` for the reason the release row gives; the golden
path builds the one ABI of the device it walks, which is quicker.

```sh
cd mobile && fvm flutter build apk --debug \
  --target-platform android-arm64,android-x64
ls -l android/app/src/main/jniLibs/*/libkeepclone_flutter.so
unzip -Z1 build/app/outputs/flutter-apk/app-debug.apk 'lib/*'
adb -s <serial> install -r build/app/outputs/flutter-apk/app-debug.apk
adb -s <serial> shell am start -n dev.keepclone.keepclone/.MainActivity
adb -s <serial> shell run-as dev.keepclone.keepclone ls -l files
adb -s <serial> logcat -d -v brief | grep -i "content hash"   # silent unless stale
```

---

---

## Does the running stack actually work?

### `docker compose up --build -d`

**Who** both · **Reference** [`backend/README.md`](../backend/README.md#run-it)

Postgres and the backend on `:8080` — two services from one file at the
repository root, schema migrated on startup
([`doc/architecture/deployment.md`](architecture/deployment.md)). That is
the whole deployment, and it is also the precondition for every check
below. Once per clone in the sense that matters: everything that talks to
a server needs this first. Nothing listens on `:9090`: the browser's
client is F099's, and the app is the Android shell, which reaches the
API from the device.

**It is machine-wide.** The compose file fixes `name: keepclone`, so every
worktree on this machine shares one stack and whichever session started it
last decides which revision it is. Rebuilding it to fix your own run
replaces everybody else's; where that matters, bring up
[a stack of your own](#web_portport-backend_portport-docker-compose--p-project-up---build--d)
instead.

```sh
docker compose up --build -d
docker compose ps --services       # db, backend
curl localhost:8080/actuator/health
```

### `WEB_PORT=<port> BACKEND_PORT=<port> docker compose -p <project> up --build -d`

**Who** both · **Reference**
[`backend/README.md`](../backend/README.md#a-stack-of-your-own)

A stack that is nobody else's. The compose file fixes `name: keepclone`, so
the stack above is machine-wide: every worktree shares it, and rebuilding it
to suit one branch replaces the one everybody else is running against. `-p`
overrides that name — containers, network and database volume all separate —
and both published ports are already variables, `${BACKEND_PORT:-8080}` and
`${WEB_PORT:-9090}`.

Move both, not one: the backend's allowed origin defaults from
`WEB_PORT`, so a stack with only the backend moved would allow the shared
stack's origin, and the smoke test's `--web-url` would not match it.

Reach for it when a check has to run against *this* branch's server, which
is most often the smoke test below. Every check that talks to a server
takes an address: `--base-url`, `--web-url`, `--server-url`. Take it down
with the same project name, and `-v` so its database goes too.

```sh
WEB_PORT=9091 BACKEND_PORT=8091 \
    docker compose -p keepclone-mine up --build -d
docker compose -p keepclone-mine down -v
```

### `cd backend && python3 tool/smoke_test.py`

**Who** both · **Reference**
[`backend/README.md`](../backend/README.md#check-it-end-to-end)

Drives every endpoint over HTTP against a running stack: account
creation, two-device enrolment, key material, push and pull, deletion and
both purges, key management, account isolation, version negotiation, and
a pull from beyond the log's end answered as a log restored from an older
backup. It belongs to no task's done gate, because it needs a stack that no test
task brings up — which is exactly why it is worth running by hand after a
change to the wire.

`--base-url` is the API and `--web-url` the one origin it must allow:
the last section checks that the API answers a browser's preflight from
that origin and from no other, which needs nothing served there. Point
both at a stack of your own when it is not the shared one.

```sh
cd backend && python3 tool/smoke_test.py
cd backend && python3 tool/smoke_test.py \
    --base-url http://localhost:8091 --web-url http://localhost:9091
```

### `cd core && KEEPCLONE_SERVER_URL=<url> cargo test -p keepclone-core --test live_sync --test live_convergence --test live_account --test live_session --test live_attachments -- --ignored`

**Who** both · **Reference**
[`core/doc/architecture/sync.md`](../core/doc/architecture/sync.md#the-live-tests),
[`core/doc/architecture/account.md`](../core/doc/architecture/account.md#the-live-run),
[`core/doc/architecture/attachments.md`](../core/doc/architecture/attachments.md#the-live-tests)

The core's sync engine and the account's lifecycle through the facade
against a real backend.
`live_sync` drives the wire on the settings record: two devices converging
on concurrent edits, a replayed push that stores nothing new, a fresh
device reading a checkpoint and its tail, a record deleted on one device
gone on the other. `live_convergence` drives every record as a document:
each row of the convergence table (a pin while typing, lines added against
a line edited, one line typed on both, a note open on both, the same and
different checklist items dragged), a repair an import leaves, labels
created and renamed on two devices, a device name, a fresh device's
bootstrap, a device back after the horizon against one behind within
it, an edit sent from an exit flush after another device deleted the
note for good, refused and kept as a copy, and a delete refused
`record_changed` over a restore the deleting device never applied, the
note fetched back onto both devices. `live_account` drives the
lifecycle: an account created, enrolled on, opened and bootstrapped
through the facade alone, a second device joined with the recovery code,
a passphrase letting a third one in, a wrong secret leaving no session,
a device revoked by its row id, and a sign-out
after which the same database cannot be unlocked. `live_session` drives
the same ground through the *application API* instead: one `dispatch`
from a server address to an open account and back to none, over the
session's defaulted ports — and it names no crate but `keepclone-core`,
which is what says a native binding can reach a server through the
facade alone. `live_attachments`
drives the blob store: a picture attached on one device opened on a
second, a removal that deletes it on the account, an address a device
deleted answered `blob_deleted` on both a download and an upload, and
a picture sent up from one session and down on another through the
parked transfer, each call spawned on a `LocalSet` and a keystroke
answered while it is out.
Each test creates its own account, whose keyring its first device
generates.
Every test is ignored without `--ignored`, and fails — never passes
vacuously — when the variable is unset or the server does not answer.
Either file runs alone with its one `--test`.

Run it against a stack of your own, brought up from this branch, after a
change to the engine, the document's sync surface, the facade, the
account's lifecycle, a note's attachments, the wire or the backend's
sync, auth or attachment slices. Never against the shared stack: a
branch that edits `V1__init.sql` cannot start on the shared stack's
database volume.

Start that stack with the server's nightly clean-up running every two
seconds, `KEEPCLONE_SYNC_MAINTENANCECRON="*/2 * * * * *"` in front of
its `docker compose … up`
([`backend/README.md`](../backend/README.md#when-the-nightly-clean-up-runs)).
One case, a rejoin after a purge whose tombstone was collected, waits a
minute for that clean-up and fails without it.

```sh
cd core && KEEPCLONE_SERVER_URL=http://localhost:8091 \
    cargo test -p keepclone-core --test live_sync --test live_convergence \
    --test live_account --test live_session --test live_attachments \
    -- --ignored
```

### `cd core && KEEPCLONE_SERVER_URL=<url> KEEPCLONE_DATABASE_CONTAINER=<container> cargo test -p keepclone-core --test live_restore -- --ignored`

**Who** both · **Reference**
[`core/doc/architecture/sync.md`](../core/doc/architecture/sync.md#the-live-tests),
[ADR-0045](adr/0045-a-restored-log-is-found-by-its-identity.md)

Whether two devices signed in across a server restored from an older
backup end with every note: the database dumped with `pg_dump`, a note
made, the dump put back with `pg_restore`, a note made on the other
device. It runs both in the stack's Postgres container through
`docker exec`, so it needs that container's name — `<project>-db-1` for a
stack started with `docker compose -p <project>`.

**It restores the whole database**, so it is a binary of its own and runs
alone: anything else on the same server loses what it wrote since the
dump. Never against the shared stack. Run it after a change to how a
device finds or answers a restore: the log's identity, Seen, the restart,
the put-back.

```sh
cd core && KEEPCLONE_SERVER_URL=http://localhost:8091 \
    KEEPCLONE_DATABASE_CONTAINER=keepclone-mine-db-1 \
    cargo test -p keepclone-core --test live_restore -- --ignored
```

### The shell on the emulator, against the packed release library

**Who** both · **Reference**
[`mobile/doc/architecture/android-build.md`](../mobile/doc/architecture/android-build.md)

The one question no host run answers: whether the `.so` Gradle packed
answers real commands on a device. The app's own screens are what ask
them — the core starting, a connection tested, an account made and
opened — and `10.0.2.2` is the emulator's route to the stack on
`:8080`. An account made here stays on that stack.

**What each step shows when the core answered.**

- **First launch, with the app's data gone:** the connect screen —
  "keepclone", "Connect this device to your server to sync your
  notes.", a Server address field and Test connection. The start
  screen ("Starting…") comes first and is gone before a screenshot
  catches it. `install -r` keeps the account the app already had, so
  `pm clear` comes first, and it signs the device out.
- **Test connection at `http://10.0.2.2:8080`:** "Connected. This
  server can create new accounts.", the API key and recovery code
  fields, and "Create a new account instead".
- **Create a new account instead, then Create account:** the Notes
  list, empty, under "Save your recovery kit?"; Not now closes it. Add
  a note and go back, and the list shows it.
- **Force-stop, then launch:** the same list with the same note,
  reached without a tap, and the kit question over it again: it is
  asked at every launch until the kit is saved. Nothing between the
  launch and the list stays long enough to catch.

**Three things it is the only check for.** That the packed **release**
library answers at all: the "Connected" line and the list are its
answers. That the enrolment's two secrets go through the real Android
keystore and come back: after the force-stop, the list with the note is
reached only if `SecureStoreAdapter` read both entries. A secret that
did not come back shows a sentence about the phone's keystore on the
start screen, or the connect screen, instead. The golden path
force-stops and relaunches too, but on a debug build, which it needs
for `run-as`; this is the same relaunch on the build that ships, with
its compiled Dart and its own manifest. And that a library whose
binding hash differs from the Dart side's **stops** the app rather than
answering — `flutter_rust_bridge` compares a content hash baked into
both halves and throws `Bad state: Content hash on Dart side (…) is
different from Rust side (…)`, which the `logcat` line finds. The hash
does not move with every change to the binding, so an older library
whose hash still matches runs unnoticed (the debug row has the case).

`run-as` refuses a release build, so reading the store's own file needs
`adb root` (and `adb unroot` afterwards); what it shows is three
entries named `keyring`, `device_token` and `server_base_url` under
flutter_secure_storage's prefix, each holding ciphertext.

```sh
cd core && cargo ndk -t arm64-v8a -t x86_64 \
    -o ../mobile/android/app/src/main/jniLibs build --release -p keepclone-flutter
cd mobile && fvm flutter build apk --release \
  --target-platform android-arm64,android-x64
adb -s <serial> install -r mobile/build/app/outputs/flutter-apk/app-release.apk
adb -s <serial> shell pm clear dev.keepclone.keepclone   # signs the device out
adb -s <serial> shell am start -W -n dev.keepclone.keepclone/.MainActivity
adb -s <serial> exec-out screencap -p > /tmp/connect.png
# connect, create an account, add a note; then:
adb -s <serial> shell am force-stop dev.keepclone.keepclone
adb -s <serial> shell am start -W -n dev.keepclone.keepclone/.MainActivity
adb -s <serial> exec-out screencap -p > /tmp/relaunched.png   # the note
adb -s <serial> logcat -d -v brief | grep -i "content hash"   # silent unless stale
```

A Dart-only hot restart is the fourth, and it needs a debug run rather
than an APK: `flutter run --pid-file=<file>` and then `kill -USR2` on
that pid, which is hot restart without a terminal to type `R` into.

```sh
cd mobile && fvm flutter run -d emulator-5554 --debug --pid-file=/tmp/run.pid
kill -USR2 $(cat /tmp/run.pid)
```

### Driving the emulator by hand

**Who** both · **Reference**
[`mobile/tool/golden_path_check.py`](../mobile/tool/golden_path_check.py)

What a by-hand device step needs to know; each of these cost a session
time to find.

- **Name the device.** With a phone attached as well, a plain `adb` call
  fails with "more than one device/emulator". Give every call
  `-s emulator-5554`, or the phone's serial.
- **Offline means switching the radios off, on a device joined at its
  network address.** The address a device joined at decides which switch cuts
  the app, and it is fixed when the device joins. At `127.0.0.1:8080`
  through `adb reverse tcp:8080 tcp:8080`, adb carries the traffic over
  the USB cable: switching Wi-Fi and data off does nothing, and
  `adb reverse --remove tcp:8080` stops new connections but not the one
  the app already holds, which goes on syncing. So a device a check
  takes offline is joined at its network address first:
  `http://10.0.2.2:8080` on the emulator, the host's LAN address on a
  phone. A device joined on the reverse signs out and joins again with
  its recovery kit. Then `adb -s <serial> shell svc wifi disable` and
  `adb -s <serial> shell svc data disable` take it offline, and the same
  two with `enable` bring it back; adb stays up over USB throughout. The
  app's Sync screen then reads "Offline. Your changes are saved on this
  device." at once, and "Everything is synced" a few seconds after the
  radios are back. Do not cut a connection with `adb reconnect`: it took
  a phone off `adb devices` until USB debugging was allowed on the phone
  again.
- **To hold a pull until a chosen moment, pause the server, not the
  device.** A step that needs another device's change to land just
  after a tap — inside the 4-second "Note moved to trash" notice, say —
  cannot wait for the 5-second sync cadence. Hold the change at a stack
  of your own (`backend/README.md`), in this order. Send the app to the
  background with Home: a backgrounded app runs no pass. Make the
  change on the other device and let it sync. Then
  `docker compose -p <project> pause backend`. Bring the app back: its
  pass asks at once and waits on the paused server. Do the step. Then
  `docker compose -p <project> unpause backend`, and the waiting pull is
  answered within milliseconds. There is no rush between the two: a
  call to a paused server gives up after 10 seconds and the next pass
  asks again at once, so a pull is always waiting. The pause works the
  same over `adb reverse`, so the device keeps the address it joined
  at. Never pause the shared stack on `:8080`.
- **The emulator's network throttle does nothing here.**
  `adb emu network speed gprs` reports success and an upload still runs
  at full speed. A slow link needs `tc` on the emulator's `eth0` under
  `adb root`.
- **`adb shell input text` is unreliable.** The first character typed
  right after focusing a field is often lost, `#` starts a comment in
  the device shell, and non-ASCII characters throw. Wait after the tap,
  send `#` as `KEYCODE_POUND`, and check what the field holds.
- **Host load causes ANRs.** With the load average above about 10, the
  app and System UI answer late, taps are lost, keys double or drop and
  ANR dialogs appear. A by-hand step reads what it sees beside
  `uptime`; the golden path checks the load itself and prints it with
  every failure (its row below). Wait for the load to fall and run
  again.
- **Gboard either floats or docks, and only a cold boot was seen to dock
  it.** Floating, it draws a toolbar or a whole keyboard over the app
  and gives the app no inset, so a "keyboard open" frame lays out as if
  the keyboard were shut — a layout no phone has. Nothing in reach
  docked a floating Gboard: not
  `adb -s <serial> shell settings put secure show_ime_with_hard_keyboard 1`,
  not Gboard → Physical keyboard → "Show on-screen keyboard", not the
  toolbar menu's item of the same name, not dragging the keyboard to the
  bottom edge, not Gboard's Resize. After a cold boot (the bullet after
  next) it came up docked with the setting at 0. It stayed docked
  through `adb -s <serial> shell input text` and `input keyevent`; what
  floats it again was not found. Setting `hw.keyboard=no` in the AVD's
  `config.ini` was not tried here. Read which state it is in before a
  frame: docked, the keyboard spans the width and the app's bottom bar
  sits above it, and
  `adb -s <serial> shell dumpsys window windows | grep -A16 'InputMethod}:'`
  shows `mGivenContentInsets` with a top smaller than the window's
  height. A frame taken right after tapping a field can miss a keyboard
  the dump already reports. Leave the setting at 0, the value the golden
  path and the other steps were written against.
- **The emulator's Gboard never composes, docked or floating.**
  `adb shell input text` does not pass through the keyboard's keys, so
  a check of what the keyboard does types with
  `adb -s <serial> shell input tap <x> <y>` on a key whose place is read
  off a frame. A word typed that way, with the suggestion strip showing
  it, still leaves `mComposingTextStart=-1`
  (`adb -s <serial> shell dumpsys input_method | grep mComposingTextStart`).
  So a check of anything composing — the underline, an input restart —
  needs a phone: that is the editor's by-hand gate in
  [`editor.md`
  ](../mobile/doc/architecture/editor.md#a-write-keeps-the-keyboards-composition-where-its-characters-stand).
- **A cold boot empties `adb reverse` and leaves the launcher in front.**
  After `emulator -avd <avd> -no-snapshot-load`,
  `adb -s <serial> reverse --list` prints nothing and the launcher is
  the resumed activity, so the app reaches no stack and a frame shows
  the home screen. Wait for `adb -s <serial> shell getprop
  sys.boot_completed` to print 1. Then lay the reverse again for the
  port the device joined at, with
  `adb -s <serial> reverse tcp:8080 tcp:8080`, and read it back with
  `reverse --list`. Start the app with
  `adb -s <serial> shell am start -W -n dev.keepclone.keepclone/.MainActivity`.
  Before the first frame, check that
  `adb -s <serial> shell dumpsys activity activities | grep topResumedActivity`
  names it. A headless boot also leaves the user locked
  ([`android-build.md`
  ](../mobile/doc/architecture/android-build.md#a-headless-emulator-boots-with-the-user-locked-and-hides-every-app)).

### `cd mobile && python3 tool/golden_path_check.py`

**Who** maintainer, or an agent with a device attached · **Reference**
[`mobile/tool/golden_path_check.py`](../mobile/tool/golden_path_check.py)

Drives the whole golden path on a connected device or emulator — enrol,
create a note, edit it, format it, label it, trash it (undoing that
once from the notice before trashing it again), and sync each of
those — reading the screens through `adb` and the results out of the
core's own SQLite file on the device. It is the only check that sees
what a person sees, which is the class of defect the widget tests
structurally cannot reach, and the only one that reads what the phone
wrote: a record sealed and delivered, the outbox drained, the cursor
moved, and the walked note's entry in `note_index`.

**What it needs.** A device *and* a running backend of the branch — a
stack of your own, since enrolling creates an account. The core's
library packed into `jniLibs/` first (the `cargo ndk` row above), since
Gradle packs only what is there. A **debug** build, which the script
makes itself unless `--skip-build`: `run-as` reads an app's private
files only when it is debuggable, so a release build cannot be read at
all. `sqlite3` is Python's; nothing else is installed.

**It wipes the app's data on the device it runs on.** Its first step is
`pm clear`, so a phone or emulator signed in to an account is signed out
and empty afterwards, and has to join that account again.

`--server-url` is the address as the *device* spells it: `10.0.2.2` is
the emulator's route to the host, and a phone on the LAN needs the
host's LAN address. Over `http://` the walk ticks the box beside the
connect screen's warning, and it fails when the box is missing for an
`http://` address or shown for an `https://` one: it is where the real
core's verdict meets the real screen.

**A loaded host fails an emulator run before its own steps.** The
emulator loses taps, doubles or drops keys and raises ANR dialogs, and
the app's start can stop at the keystore. So on an emulator the run
reads the host's 1-minute load average after its build and install;
above `--max-load` (8 by default) it waits up to three minutes for the
load to fall, printing it, and then stops before `pm clear`, with the
app's data as it was. On a phone, which runs the app on its own CPU,
the load is printed and does not stop the run. The server address, the
title and the body are read back and retyped once, so a mangled server
address fails as a typing failure, not as the server's. **Read a
failure beside the load it prints:** every failure gives the load at
that moment, names a starved
emulator when it is above the threshold, and quotes what was on screen
— the start screen's sentence, or a system dialog over the app. A
failed connection test also says what the address field held and
whether the server still answers the host. On an emulator, run it
again at a lower load before calling a failure the app's or the
server's.

```sh
cd mobile && python3 tool/golden_path_check.py
cd mobile && python3 tool/golden_path_check.py \
    --server-url http://10.0.2.2:8091
cd mobile && python3 tool/golden_path_check.py --max-load 12   # run anyway
cd mobile && python3 tool/golden_path_check.py --device <serial> \
    --server-url http://<host LAN address>:8091 --skip-build
```
