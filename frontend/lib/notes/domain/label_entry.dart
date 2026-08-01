/// Which of the four states a label entry is in.
///
/// Stored as the discriminator on the `labels` row and written to the labels
/// record's payload, so this one enum is the shape on screen, in SQLite and
/// on the wire.
enum LabelState {
  active('active'),
  trashed('trashed'),
  merged('merged'),
  purged('purged');

  const LabelState(this.wireName);

  final String wireName;

  static LabelState fromWire(Object? value) {
    for (final state in LabelState.values) {
      if (state.wireName == value) return state;
    }
    throw FormatException('unknown label state: $value');
  }
}

/// One label, in exactly one of four states
/// (`doc/adr/0018-records-on-the-wire.md`).
///
/// The point of the shape is that **an id always resolves**: there is no
/// missing-label state to mistake for a bug, so a note may reference a label
/// that no longer exists without anything being wrong.
///
/// Entries are never dropped merely because they are trashed, merged or
/// purged. The labels record merges by union, so any device holding an older
/// copy would resurrect a dropped entry -- persistence is a requirement of
/// the algorithm, not a convenience.
sealed class LabelEntry {
  const LabelEntry({required this.id, required this.updatedAt});

  final String id;

  /// When this entry last changed, which is what decides a merge.
  ///
  /// A client timestamp, so it is only as good as the device's clock. That
  /// is acceptable here for the same reason last-write-wins is acceptable
  /// for a note: the loser is a label name, and the user can retype it.
  final DateTime updatedAt;

  LabelState get state;

  /// The name a user sees, or null for an entry that has none -- merged
  /// away, or purged. Implemented per state rather than switched over, so a
  /// fifth state could not be added without answering the question.
  String? get displayName;

  /// The winner when two devices hold different versions of the same entry.
  ///
  /// Later [updatedAt] wins. Equal timestamps are broken by state order and
  /// then by name, because convergence needs a *total* order -- two devices
  /// that disagree about a tie would never settle.
  static LabelEntry newerOf(LabelEntry a, LabelEntry b) {
    final byTime = a.updatedAt.compareTo(b.updatedAt);
    if (byTime != 0) return byTime > 0 ? a : b;
    final byState = a.state.index.compareTo(b.state.index);
    if (byState != 0) return byState > 0 ? a : b;
    return a._tieBreaker.compareTo(b._tieBreaker) >= 0 ? a : b;
  }

  /// The state-specific payload, used only to break a timestamp tie.
  String get _tieBreaker;
}

/// The labels record's merge: **union by id, last-write-wins per entry**.
///
/// This is the one place a record is not applied as a blind overwrite, and
/// therefore the place someone will "fix" to match the pattern everywhere
/// else. Overwriting loses a label created concurrently on another device,
/// which is the whole reason the label set is a map of entries rather than
/// one last-write-wins blob (`doc/adr/0018-records-on-the-wire.md`).
Map<String, LabelEntry> mergeLabelEntries(
  Map<String, LabelEntry> a,
  Map<String, LabelEntry> b,
) {
  final merged = Map<String, LabelEntry>.of(a);
  for (final entry in b.values) {
    final existing = merged[entry.id];
    merged[entry.id] = existing == null
        ? entry
        : LabelEntry.newerOf(existing, entry);
  }
  return merged;
}

/// A normal label.
final class ActiveLabel extends LabelEntry {
  const ActiveLabel({
    required super.id,
    required super.updatedAt,
    required this.name,
  });

  final String name;

  @override
  LabelState get state => LabelState.active;

  @override
  String? get displayName => name;

  @override
  String get _tieBreaker => name;
}

/// In the trash: hidden everywhere, reversible, and no note was touched.
final class TrashedLabel extends LabelEntry {
  const TrashedLabel({
    required super.id,
    required super.updatedAt,
    required this.name,
  });

  final String name;

  @override
  LabelState get state => LabelState.trashed;

  @override
  String? get displayName => name;

  @override
  String get _tieBreaker => name;
}

/// An alias for another entry, produced when two devices created the same
/// name offline.
///
/// The loser becomes this rather than every note referencing it being
/// rewritten, which would be an n+1 write for a cosmetic gain.
final class MergedLabel extends LabelEntry {
  const MergedLabel({
    required super.id,
    required super.updatedAt,
    required this.into,
  });

  /// The entry this one resolves to. May itself be merged.
  final String into;

  @override
  LabelState get state => LabelState.merged;

  @override
  String? get displayName => null;

  @override
  String get _tieBreaker => into;
}

/// Deleted: the name is gone from the server, from every device and from
/// history, and the id has been stripped from every note carrying it.
///
/// What remains is a bare id meaning "something was here", so notes on a
/// device that has not caught up still resolve.
final class PurgedLabel extends LabelEntry {
  const PurgedLabel({required super.id, required super.updatedAt});

  @override
  LabelState get state => LabelState.purged;

  @override
  String? get displayName => null;

  @override
  String get _tieBreaker => '';
}
