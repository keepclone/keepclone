# The log on this phone

What the app records, kept in a file on the phone, which a person opens
from Settings → App log, reads newest first, and shares with whoever
they report a problem to. The slice page is
[`slices/log/log.md`](../slices/log/log.md).

Google Keep has no log a person can open: its "Help & feedback" attaches
system logs to a message sent to Google. This app has no such channel,
and the person reporting a problem may be reporting it to whoever runs
their own server, so the log has to reach the person. Android apps that
sync with a server the person chose do it this way: DAVx⁵ shares its
debug info through the share sheet, and Signal shows its debug log
before it is sent.

```text
SD  a push answered 503, twice, then 200

core (application)                       shell
 record pass ends ServerUnavailable 503
  first in the run  -> Logged{warning, "Notes sync: the server is not
                       answering right now (HTTP 503) (after 1 pass
                       that ended: completed)"}
                                         ─► Logger('core')
 next pass ends 503 -> counted, no event      ─► root listener
 next pass Completed-> Logged{info, "Notes sync: completed (after 2           ├─► logcat (INFO+ in release)
                       passes that ended: …HTTP 503)"}                        └─► the file (the chosen level)
                                         Settings → App log ─► LogScreen
```

## Two places each record goes

`lib/app_logging.dart` keeps the one `Logger.root.onRecord` listener.
It writes each record to two places, each with its own threshold:

```yaml
logcat:
  where: debugPrint, tag flutter
  threshold: every level in a debug build, INFO and above in release
the file:
  where: app_log.jsonl in the app's support directory, beside the
    database
  threshold: the level the person chose, whatever the build
root level: the lower of the two, following the choice as it moves
```

So "Everything" in a release build keeps `FINE` lines the file shows
and `logcat` does not. `logcat` keeps the lines and levels it always
had; the core's lines join it, under `Logger('core')`.

`main()` sets the listener up first after the binding, which the file's
directory needs. The file opens behind it: the startup line and
anything written before the directory has answered are queued, not
lost. The level is read from the keystore beside the theme mode, before
`runApp`. Until it answers, `KeptLog` holds each record with the time it
was written, then keeps it only if the level read keeps it: judged at
the default instead, "Off" would keep the startup line on every launch.
A record below information written then is not built at all, since the
root's level is still the default's.

## The core's lines arrive as an event

The core logs through no crate. It decides which of its pass endings
are worth a line — the rule is the same on every platform (P001) — and
raises each as `CoreEvent.logged { level, line }`
(`core/doc/architecture/application-api.md`, "The log's lines").
`lib/core/core_log_lines.dart` writes each through `Logger('core')` at
the mapped level, so it reaches both places as a shell record does:

```yaml
LogLevel.debug:   FINE
LogLevel.info:    INFO
LogLevel.warning: WARNING
LogLevel.error:   SEVERE
```

`main()` listens before the first `Command.start`, because the core
raises nothing unasked before it and a later listener misses what that
start raised.

**A failure that repeats is two lines, not one per pass.** A pass is
due every five seconds, so a week of 503s would otherwise be about
120,000 lines, and the line that says when it started would be pushed
out of the file. The core says an ending when it differs from the last
one said for that pass, and the line that ends a run says how many
passes it lasted.

## What a line may carry

The person may send the log to anyone: the maintainer, an operator, a
public issue. So a line carries what tells failures apart and nothing
that a note holds or that points at a person:

```yaml
may:
  - time, level, the logger's name, the message
  - app version, core version
  - HTTP status codes; a pass outcome's case and its numbers
  - error kinds, and the core's error messages (a storage fault names
    SQLite's message)
  - counts: passes, rows, pictures
  - record ids and blob hashes: random or derived from ciphertext, and
    what the server already stores
must not:
  - note text, titles, checklist items, label names, device names
    (sealed content; ADR-0001, doc/security.md)
  - the server's address, the account id
  - key material, the passphrase, the recovery phrase, the device token
  - a Reply or a Note printed whole: a freezed toString prints every
    field
```

`core/crates/keepclone-core/tests/application_log.rs` drives every way
a pass fails over an account holding a marked note, label and checklist
item, and checks no line carries a marker, the server's address or the
token. A record the shell writes is held to the same list by review:
each `Logger` call names a case, a count or a status, and an error is
logged through its `toString`, which for `CoreRefused` names the
failure's case and nothing it carries: `labelNameInUse` carries the
label's name, which the generated `toString` would print
(`test/core/core_client_test.dart`, `test/app_logging_test.dart`).

## The file

```yaml
format: one JSON object per line — time (ISO 8601 with its UTC
  offset), level, logger, message, and error and stackTrace when the
  record has them
order: every write, read and clear runs after the one asked before it,
  so two records added together land as two whole lines
caps: 5 MB and 30 days, kept when the file opens and after a write
  that took it past 5 MB, by dropping the oldest until three quarters
  of it is left; written through a file beside it and renamed, so a
  stop halfway leaves the old file whole
a write that fails: said in logcat, never thrown into the caller,
  which is the root listener under every Logger
a line that does not read: skipped; it is the tail of a write a stop
  cut off
```

30 days and not 7: the sync icon turns red after a week (ADR-0032), and
the line that says what started it has to still be there when the
person reports it.

## The level

Five options, kept in the keystore under `shell.log_level`, beside the
theme mode and for the same reasons
([`settings.md`](settings.md#the-theme-mode-is-the-shells-and-it-survives-a-sign-out)):
bound to no account, under a name the core never removes.

```yaml
Everything:          ALL
Information:         INFO, the default
Warnings and errors: WARNING
Errors only:         SEVERE
Off:                 OFF
```

Information by default, in release and debug alike, so the first report
already says how sync went; Off by default would make it empty.

## Sharing, and clearing

**Share** writes the log as text into `shared_log/` in the app's cache
and hands it to `LogShare.kt`, which opens Android's share sheet on a
`content://` link from the app's `FileProvider`. The text opens with a
header — app version, core version, when it was made, and a sentence
saying it holds no note content — then one record per line, oldest
first, as a mail reads from the top down. Times keep the offset they
were written with.

**Not the clipboard.** A whole log copied would sit in the clipboard's
history and a keyboard's suggestions, and a long one is cut short there.

**Clear** asks first, with the one yes-or-no question: a person about to
share the log could lose it by a slip. It empties the file and removes
the copy the last share wrote, so the question's "everything recorded
on this phone so far is removed" is true. The copy is not removed after
a share, because the target may still be reading it.

### The share sheet is granted the link through ClipData

```yaml
trap:
  binds:
    - mobile/android/app/src/main/kotlin/dev/keepclone/keepclone/LogShare.kt
```

`FLAG_GRANT_READ_URI_PERMISSION` with the link in `EXTRA_STREAM` alone
grants the target the person picks, and not the share sheet, which
runs in its own process (`com.android.intentresolver`) and reads the
file for its preview: each share then logs "Permission Denial: opening
provider androidx.core.content.FileProvider … that is not exported",
and the sheet shows no preview, though the target still gets the file.
The link is set on the intent's `ClipData` as well, which is what the
grant reaches through. That `ClipData` is the intent's, not the
system clipboard: nothing is copied anywhere.

### The provider shares one folder of the cache, and nothing else

```yaml
trap:
  binds:
    - mobile/android/app/src/main/AndroidManifest.xml
    - mobile/android/app/src/main/res/xml/log_share_paths.xml
    - mobile/android/app/src/main/kotlin/dev/keepclone/keepclone/LogShare.kt
    - mobile/lib/log/log_share.dart
```

`FileProvider` hands out a link only to a file under a path its XML
names, and throws `IllegalArgumentException` for any other. The paths
file names `shared_log/` under the cache and nothing more, so the
database and the log file in the support directory can never be linked
to. Three things must agree, or a share throws on the phone and no host
test sees it: the folder `ChannelLogShare.folder` writes into, the
`path` in `log_share_paths.xml`, and the authority `LogShare.kt` asks
for, which is the manifest's `android:authorities`.

`FileProvider` is `androidx.core`'s, which is already on the app
module's compile classpath, as what Flutter and its plugins pull in:
`LogShare.kt` compiles with no dependency line, and no library entered
the APK for it.
The link is granted to the target the person picks, for as long as it
holds the intent.
