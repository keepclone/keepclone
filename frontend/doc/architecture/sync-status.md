# What sync says about itself

One value, read by every surface that shows any of sync. Where the facts it
is built from come from: [`outbox-gate.md`](outbox-gate.md) for the held
rows, [`sync-engine.md`](sync-engine.md) for the quarantined versions.

`SyncStatusTracker` holds one `SyncStatus`, `SyncModule.status` publishes
it, and every surface that shows any of sync reads that one value. Before
this there were two counts of the same thing — the notes list's and the
account screen's — each refreshed by hand after a different set of actions,
and a device that was syncing fine looked exactly like one that had been
broken for a week.

**The tracker only keeps it true; the derivation is a pure function.**
`SyncStatus.from` takes the facts read together — the persisted last
success, the pending count, the held rows, the quarantined versions,
whether the build is below the API floor, and whether the last attempt was
unreachable or failed — and returns the state, the severity and the remedy.
It can therefore be tested exhaustively without a clock, a database or a
stream, and the tracker is left with subscribing, persisting and re-reading.

**The rows ride on the value, not beside it.** `SyncStatus` carries the
`OutboxHoldDetail`s and `QuarantineDetail`s themselves, not their lengths,
so the screen that names a record and the icon that counts them are one
fact rendered twice. A screen that loaded its own list would be the `F001`
defect again, one layer up. That makes **value equality load-bearing**: the
tracker republishes on every attempt whether anything moved or not, so
`SyncStatus`, `OutboxHoldDetail` and `QuarantineDetail` all compare by
value — with `listEquals` from Flutter's foundation rather than
`package:collection`, which is a transitive dependency only and would trip
`depend_on_referenced_packages`. Get that wrong and the five-second tick
rebuilds the notes grid.

**`SyncStatus.needingAttention` is the filter everything derives from.**
It is `held` minus the rows held under `frozen-by-owning-domain`, because
that one is not a fault: it is a version waiting on the note's own editor
([ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md)),
and it clears when the user closes the note. State, severity and remedy all
read the filter, so such a row makes nothing amber — while
`pendingChangeCount` still counts it, so the shell says an edit is waiting
rather than looking synced. Before the reason was split, a version arriving
under an open editor turned the app bar amber.

**`RecordAttention` is the same facts keyed by record instead of by
direction** (`sync/domain/record_attention.dart`). A record can be held
outbound *and* quarantined inbound, and what the user is told depends on
both: `isFrozen` (this device may not write it — a quarantined version, or
the ladder's read-only rung), `hasWaitingEdit`, `isHeldByItsDomain`,
`canRetry` and `isSuperseded`. `canRetry` is the one worth reading twice:
retrying a record whose inbound side is held only re-queues a row the next
gate pass holds again, so the button is a lie there. `recordsNeedingAttention`
groups the filtered list; `attentionFor` groups the whole of it, because a
note's editor is the one surface that reports the note's own domain holding
a version.

**Three states, because the icon aggregates over everything.** `synced`,
`waiting`, `attention`. "Syncing now" is not among them: it would be an
answer to a question only the account screen's button asks, and that button
spins on its own. Attention is where being honest costs something — a held
row is an undelivered edit, and a quarantined version is content this device
knows it does not have.

**Offline is a state, and it escalates.** Quiet while the last success is
recent, `attention` once nothing has synced for 24 hours, queued work or
not: a device that has not pulled in a day is showing stale notes. A device
that has never synced measures that window from when the tracker started,
because a day of not reaching the server is the same fact either way. That
escalation is the whole point — without it "offline for a minute" and "the
server address moved last week" look identical again.

**The last successful sync is durable**, in `key_value` beside the pull
cursor (`last_successful_sync`, ISO-8601 UTC). A timestamp that reset every
launch could only say "not since this app opened", which every healthy
device is true of for its first five seconds. A value that will not parse
reads as "never": a status is not worth failing a launch over.

**Severity is the domain's and loudness is the shell's**
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md) §6,
[ADR-0028](../../../doc/adr/0028-outbox-gate.md) §6). `RecordHandler` declares
`holdSeverity` — abstract with no default, like `fetchedWhen` and
`resolveFork`, so a kind added later cannot inherit an answer nobody thought
about. Notes and labels are `local`, settings and devices `systemic`. The
gateway routes the question (`severityOf`), the status takes the worst
outstanding, and the icon renders it as colour: the warning token for
`local`, `colorScheme.error` for `systemic`. A quarantined version with no
kind at all counts as systemic — it failed before anything could say what it
was, so it cannot be ruled out as the account's own state.

**Colour is never the only carrier.** Amber is this app's seed colour, so
`colorScheme.tertiary` and its neighbours are all in that family and a
warning drawn from one would read as decoration; the warning is an explicit
token per brightness, in the `StatusColors` theme extension. The same
sentence the colour stands for is on the tooltip and on the icon's semantics
label.

**Every attention state names exactly one remedy** — sync now, update the
app, or report — derived from the typed hold and quarantine reasons, worst
first. `undecryptableEnvelope` sits under "sync now" deliberately: a key
that has not arrived yet does arrive, and the retry is what applies the
record then.

**Which record, and what to do about it, is three surfaces reading the same
value.**

- **`RecordsNeedingAttentionScreen`** (`sync/presentation/`) lists every
  held row and every quarantined version with its kind, the head of its
  record id, the reason in the user's terms and — where the server named
  one — its code. It offers `Retry` where `canRetry` says one can work
  (`SyncModule.retryHeldRecord`, then a refresh), and `Copy detail`
  always. Reached from a tile on the account screen, which is absent while
  nothing is held.
- **`SystemicHoldBanner`** is the escalation ADR-0026's "Escalation, not
  lockdown" asks for: a held note is a marker on one note, a held settings
  record is systemic and raises an app-level banner. It sits between
  `UpdateRequiredBanner` and `RecoveryKitBanner` in the notes list, and
  stays down while the first of those is up — a client below the API floor
  is systemic by definition, and two banners for one fact is one too many.
- **The note itself.** `NoteCard` takes an `attentionMessage` — a plain
  sentence, resolved by the list from `attentionMessagesFor`, so notes'
  presentation never imports sync's domain types — and marks the card with
  the reason on the marker rather than only in its colour. The editor
  resolves `attentionFor` once and, for a record this device may not write,
  refuses the edit everywhere at once: title, body, labels, pin and
  archive. They all assemble the same snapshot, so a pin that quietly
  queued a row the gate would hold makes "read-only" a lie. Above the title
  it says why, and that what is on screen is this device's own last
  version.

**There is no discard action, and that is a decision.** ADR-0028 §5's
"discard when superseded" is the engine's: the gate lets a newer row past a
permanently rejected one, and delivery drops the rows it supersedes
(`SyncRepository.discardSuperseded`). Retry is the safe superset — it drops
every held row for the record and re-assembles from the domain tables — so
a discard the user could press could only cancel an undelivered edit while
the shell went quiet over a stale copy on the server, which is the loss
ADR-0024's "What the user sees" exists to prevent. Where a newer row is
waiting behind a held one, the list says so in words instead.

**Nothing on that screen is note content.** It names records, and both
reportable types are constructed so that they have no field which could
carry a payload — which is what makes `Copy detail` safe to hand a user for
a bug report ([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)
§9). "Which note is this?" is answered by the marker on the note's own
card, not by putting a title on the list.

**A fact this rests on has to reach it within one tick.** The model has been
honest since `F001`; twice it was told too late, and both times the surface
was confidently wrong rather than merely behind.

- **That the server cannot be reached** arrives from a `SyncUnreachable`
  outcome, and nothing else sets it. That outcome needs an attempt to have
  *failed*, so it could not arrive before the platform gave up on a dropped
  route — over two minutes, during which the app bar showed the checkmark.
  The bound that fixes it is on the request, in `ApiClient`, and the reasoning
  is on [`sync-scheduler.md`](sync-scheduler.md).
- **That an edit is queued** arrives from `SnapshotQueue.onQueuedWith`, which
  `SyncModule` installs as `refreshStatus`. The tracker re-reads on an
  outcome and on nothing else, so before the hook a debounced edit was
  uncounted for the five-second window and then until the next tick published
  something — a checkmark over an undelivered change for up to ten seconds.

Neither is about how the status is rendered, and neither needed a new state:
`waiting` is already reached from `pendingChanges > 0` or
`lastAttemptUnreachable`. The status was right about what it knew; it was
told late.

**The tracker owns no timer.** The scheduler ticks while a session is
active and publishes an outcome each time, so staleness is re-evaluated at
least that often; while suspended there is no session and the login screen
is what is on screen. A timer here would also have to be unwound in the
widget-test harness, whose teardown ordering is already load-bearing. The
cost is that staleness rides somebody else's loop — a change that stopped
that loop with a session live would freeze the icon.

**Teardown order: tracker first, then scheduler.** The scheduler owns the
`updateRequired` notifier the tracker listens to, and disposing a notifier
that still has listeners surfaces as a flake somewhere else entirely.
