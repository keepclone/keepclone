/// How long ago [when] was, in words, relative to [now].
///
/// Coarse on purpose: it answers "is this recent, or has it been a while",
/// which is all either caller asks of a timestamp — the sync status of its
/// last successful sync, and the editor's more sheet of when the note was
/// last edited. Anything finer would change on its own every few seconds
/// without telling anyone anything.
///
/// Hand-written and English-only. Localisation is `F024`'s, and adding
/// `intl` here to format one phrase would prejudge how that task does it —
/// including whether these strings stay phrased this way at all.
///
/// A time in the future reads as `just now`: a device whose clock is behind
/// the one that wrote the timestamp is the ordinary cause, and "in 3 hours"
/// would be a confusing way to report a clock skew.
String relativeTime(DateTime when, DateTime now) {
  final elapsed = now.difference(when);
  if (elapsed.inMinutes < 1) return 'just now';
  if (elapsed.inHours < 1) return _plural(elapsed.inMinutes, 'minute');
  if (elapsed.inDays < 1) return _plural(elapsed.inHours, 'hour');
  return _plural(elapsed.inDays, 'day');
}

String _plural(int count, String unit) =>
    '$count $unit${count == 1 ? '' : 's'} ago';
