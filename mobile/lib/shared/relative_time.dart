/// How long ago [when] was, in words.
///
/// Coarse on purpose: it answers "is this recent, or has it been a
/// while", which is all its callers ask of a timestamp — the sync
/// status of its last pass, the editor's more sheet of when the note
/// was last edited or put in the trash, and, under a week, the devices
/// screen's rows through [relativeTimeOrDate]. Anything finer would
/// change on its own every few seconds without telling anyone anything.
///
/// A time in the future reads as `just now` — a device whose clock is
/// behind the one that wrote the instant is the ordinary cause, and "in
/// 3 hours" would be a confusing way to report a clock skew.
String relativeTime(DateTime when, DateTime now) {
  final elapsed = now.difference(when);
  if (elapsed.inMinutes < 1) return 'just now';
  if (elapsed.inHours < 1) return _plural(elapsed.inMinutes, 'minute');
  if (elapsed.inDays < 1) return _plural(elapsed.inHours, 'hour');
  return _plural(elapsed.inDays, 'day');
}

String _plural(int count, String unit) =>
    '$count $unit${count == 1 ? '' : 's'} ago';

/// How long ago [when] was while it is under a week old, and its local
/// date from then on: "3 days ago", then "Sep 12", with the year when it
/// is not [now]'s ("Sep 12, 2025").
///
/// A week is Android's own line: `DateUtils.getRelativeTimeSpanString`
/// turns to an abbreviated date there, and Keep's "Edited …" turns to a
/// date for an old edit. Past it, "412 days ago" makes a person count
/// back to find the phone or the key they mean. The date is local
/// because it is the calendar the person reads it against, and it is
/// taken here whatever zone [when] is in: a server stamp parses to a UTC
/// `DateTime`, whose own month and day are a day off near midnight.
///
/// Under a week it says what [relativeTime] says, a time in the future
/// included. The month names are written out: the app's words are
/// English, and twelve names cost less than a localisation package.
String relativeTimeOrDate(DateTime when, DateTime now) {
  if (now.difference(when) < const Duration(days: 7)) {
    return relativeTime(when, now);
  }
  final local = when.toLocal();
  final day = '${_months[local.month - 1]} ${local.day}';
  return local.year == now.toLocal().year ? day : '$day, ${local.year}';
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
