# `log` — the log on this phone

What the app records, kept where a person can read it and send it to
whoever they report a problem to.
[`mobile/doc/architecture/log.md`](../../architecture/log.md) is how it
is built, what a line may carry, and why.

```text
lib/log/
  log_entry.dart         one record as one JSON line; its time carries
                         the UTC offset
  log_file.dart          the file: writes in order, never throws into a
                         caller, keeps 5 MB and 30 days
  log_level_choice.dart  the five levels a person picks from, kept in
                         the keystore under shell.log_level
  kept_log.dart          what the root logger's listener hands each
                         record to: kept at or above the chosen level
  log_text.dart          the log as a person sends it: a header, then
                         one line per record, oldest first
  log_share.dart         the share sheet's Dart half: the text file in
                         the cache, and the channel call
  log_screen.dart        the screen: the level, the records newest
                         first, Share and Clear
  app_log.dart           the four wired together, for the composition
                         root
```

## What it owns, and what it does not

It owns **the file and everything a person does with it**: reading,
choosing how much is kept, sharing and clearing. It owns no record: each
slice writes through its own `Logger`, and `lib/app_logging.dart`'s one
root listener hands every record to `logcat` and to this slice's
`KeptLog`.

It owns **one piece of state outside the core**, beside the theme mode:
the level this device records. It is bound to no account, says nothing
about anybody's notes, and survives a sign-out, because the core removes
only the names it writes.

The core's lines are not this slice's either. The core raises
`CoreEvent.logged`, and `lib/core/core_log_lines.dart` writes each
through `Logger('core')`, so they reach the file the way a shell record
does and this slice reaches the core only for the keystore.

Settings reaches the screen through a callback the composition root
hands it, as it reaches the recovery kit, so `settings` depends on the
core alone.
