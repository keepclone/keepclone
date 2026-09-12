/// What this device's last collection sweep achieved.
///
/// A value of its own rather than a field on `SyncStatus`: ADR-0032 fixes what
/// that carries — what sync is doing and whether it can — and when this device
/// last tidied up is neither. It rides beside it, the way `nextAttemptAt`
/// does, and the sync screen reads the two separately.
///
/// [freedBytes] is zero for a sweep that found no orphan **and** for one the
/// rails stopped from proposing. The two are indistinguishable from here on
/// purpose: what the user is owed is "nothing was freed", and which of the
/// five preconditions was not met is a log line, not a sentence on a screen.
class BlobReclaim {
  const BlobReclaim({required this.at, required this.freedBytes});

  /// When the sweep ran, in UTC.
  final DateTime at;

  /// How much the account stopped storing, by the sizes the listing named.
  ///
  /// Taken from the stored set rather than from this device's own `blobs`
  /// rows, because an orphan is usually a blob this device never held the
  /// bytes for — a local sum would report zero for the case this exists to
  /// describe.
  final int freedBytes;
}
