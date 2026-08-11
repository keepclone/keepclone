/// Where a conflict copy came from: the record it forked off, and the
/// version its edit was based on.
///
/// A pointer, never a copy. The pre-fork versions belong to both notes
/// equally and live once, under [recordId], where retention already keeps
/// them; a history view that walks past the copy's own root follows this
/// (`doc/adr/0027-fork-detection-and-resolution.md`).
///
/// **It may dangle, benignly.** If the original is purged the pointer names
/// a record nobody holds, and a reader is expected to end at the fork and
/// say so rather than treat it as an error.
class ForkOrigin {
  const ForkOrigin({required this.recordId, required this.changeId});

  /// The note this one forked off.
  final String recordId;

  /// The version of that note the forked edit started from — the shared
  /// base, named the way every parent is named.
  final String changeId;

  Map<String, Object?> toJson() => {
    'record_id': recordId,
    'change_id': changeId,
  };

  /// Reads a fork origin, or null when the payload names none.
  ///
  /// Absence is a fact: most notes never forked. A field that is present but
  /// not a pair of ids is a broken record and throws, the same split
  /// timestamps use.
  static ForkOrigin? fromJson(Object? json) {
    if (json == null) return null;
    if (json is! Map) {
      throw FormatException('expected a fork origin object, got $json');
    }
    final recordId = json['record_id'];
    final changeId = json['change_id'];
    if (recordId is! String || changeId is! String) {
      throw FormatException('a fork origin names a record and a change: $json');
    }
    return ForkOrigin(recordId: recordId, changeId: changeId);
  }
}
