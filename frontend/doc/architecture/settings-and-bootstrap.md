# Settings, device preferences, and bootstrap

What arriving records do to the settings row, what deliberately never
reaches it, and what a freshly enrolled device fetches first. The account's
settings record as a wire object is
[`doc/architecture/account-records.md`](../../../doc/architecture/account-records.md).

## Applying a record is not always an overwrite

**Notes are overwritten; the label set is merged.** Union by id,
last-write-wins per entry, so two devices creating labels offline both keep
theirs. A note whose editor is open with an unsaved edit is the one case
where the overwrite does not happen at all — the version is held until the
session ends, and so is every version of that note arriving before the hold
is released ([`editor.md`](editor.md)).

There are exactly two places `applyRemote` is not a blind overwrite, which
makes them exactly the places someone will "fix" to match the pattern
everywhere else. The label set is one. The other is one field:

**`recovery_kit_saved` only ever goes false → true.** A device that has just
answered the prompt but not yet pushed would otherwise have that undone by an
older settings snapshot arriving, and the user would be asked again about a
kit they already saved. It is monotonic because it records an *answer* rather
than a value, and nothing in the app un-answers it — so `applyRemote` ORs it
with what is already stored instead of taking the newer side. The two
pointers beside it keep the ordinary rule, except that an absent one leaves
this device's own alone rather than clearing it.

## The settings row

**The settings row also carries the account's two settings**, and they follow
the pointers' rule rather than the flag's: `trash_window_days` and
`snapshot_cadence_seconds` are last-write-wins, and a snapshot that omits one
leaves this device's own alone. Both columns are nullable and null means
"nobody has changed it" — the defaults live in `ClientSettings`, not in the
row, so moving a default later moves it for every account that never chose.
`SettingsService` publishes them twice over: `watch()` for a screen, and a
cached `current` for the two callers that need a `Duration` synchronously —
a timer being armed and a purge cutoff being computed. The cache follows the
row rather than being refreshed on write, so signing out — which empties the
table without passing through the service — returns this device to the
defaults.

**Reading a setting must never write the row.** The settings record is
deliberately absent until something changes it
([`doc/security.md`](../../../doc/security.md)), so every accessor tolerates a
missing row and answers with the default, and choosing the value already in
force writes nothing at all.

## A device preference is not an account setting

The theme — light, dark or follow-the-system — is this installation's:
Keep's is per-device, and a phone forced into a desktop's theme is the wrong
behaviour. So are whether the trash's retention banner has been read, and how
the notes list is arranged: its order, the direction that order runs in, and
its column count. All of them live in `key_value` rows, appear in no payload,
and are read and written through `DevicePreferencesService`. Putting any of
them in `SettingsService` would break that service's one invariant — every
write there marks the settings record dirty, and a device preference must
tell the account nothing. `ADR-0018` already scopes the settings record to
*the account's* settings, so this is the boundary being named rather than a
new decision.

**It is a second service, and never a method on that one.**
`DevicePreferencesService` holds no `RecordGateway`, which is what makes the
invariant structural rather than a rule someone has to remember; the rows
underneath it are `settings/data/device_preferences.dart`, which knows keys
and strings and no vocabulary at all. It is also the door every other slice
goes through — the notes list and the trash both read a preference and
neither imports the store ([`../slices/README.md`](../slices/README.md)).

**Which of them survive signing out is a claim made once**, in
`core/database/key_value_table.dart`: `deviceScopedKeys` is the set
`AppDatabase.clearAccountData` keeps, and adding a key to it is a claim that
the key describes the *installation*.

```yaml
survives sign-out:  device_id, theme_mode
cleared with it:    trash_banner_dismissed, notes_sort_order,
                    notes_sort_direction, notes_column_count
```

The theme survives because the account leaving the device does not change
which screen the user is looking at. The other four do not, and for one
reason: each states something about *the account's* data — the window its
trash runs on, the arrangement of its notes — that the next account on this
device has never been told and has not chosen.

**A stored value this build cannot read degrades to the default.** The only
way to get one is a row written by a later release, and every reader here
answers with the shipped default rather than throwing: an unrecognised theme
is "follow the system", an unrecognised order is manual, a column count
nothing offers is two. `NotesListPreferences.fromStored` resolves the list's
three together for a reason the theme does not have — a direction only means
something on the order beside it, so a direction stored against an order that
is not reversible resolves to that order's natural one.

## Bootstrap

**Bootstrap runs before the first pull, and does not live in sync.** The
settings record id is derived, so a device that has just enrolled fetches it
by id and then fetches the addresses inside it — rendering the shell without
waiting on a cursor scan of the whole account. It is a prioritisation, not a
correctness mechanism: the same records arrive again during the pull and
apply idempotently.

The sequence is `account_bootstrap.dart`, beside `app.dart`, and it is two
statements in the order they happen. **Sync owns the *when*, the account owns
the *what*.** `SyncEngine` runs it once before its first pull, behind a flag
set only on success so a launch that starts offline still gets the fetch when
the network returns; what it runs it through is `BeforeFirstPull`, whose one
method is handed a fetch-and-apply function and can therefore do nothing
else. Putting the sequence in the engine is what the first attempt did, and
it buried a two-step dependency inside a private method in the wrong layer.

**Which records belong to which step is each domain's answer, and it cannot
be skipped.** Every `RecordHandler` declares a `RecordFetch` — the account
entry point, after the entry point, or with the cursor scan — as an abstract
member with no default, so a domain added in a year is asked at the moment it
joins record-based sync rather than by someone remembering to edit the
sequence. Composition asserts exactly one kind claims the entry point: two
would leave the order between the steps undefined, none would leave nothing
to start from.

It deliberately does *not* live on `RecordKind`, which the same instinct
suggests, because the enum is the wire's vocabulary — its values are
serialised — and whether a domain's state is wanted before the shell renders
is a property of that domain, not of its wire label. It is the same reason
`keepsOnlyNewestVersion` sits on the handler
([`record-gateway.md`](record-gateway.md)).
