/// A record the account no longer has, and whatever this device still owes
/// for it.
///
/// It exists for one situation: a device the server signed out comes back,
/// re-reads the account's log whole, and finds records it knows the account
/// had that the log no longer mentions. A purge takes every version, and the
/// tombstone that announced it is collected once every device has passed it —
/// so for a device that was gone, absence is the only evidence there is
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
///
/// What it costs is the owning domain's to say, which is why this crosses to
/// a handler rather than being acted on in sync.
class DeletedRecord {
  const DeletedRecord({
    required this.recordId,
    required this.basedOn,
    this.branch,
  });

  /// The record the account deleted.
  final String recordId;

  /// The last version the account and this device agreed on — the record's
  /// head while it was still there.
  ///
  /// It is what a copy points back at. The pointer dangles by construction
  /// here, since the record it names has been purged, and a reader is
  /// expected to end at the fork and say so
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  final String basedOn;

  /// The newest version this device queued and never delivered, or null when
  /// it owed nothing for this record.
  ///
  /// Null is the ordinary case and the quiet one: nothing was written here
  /// that the account has not seen, so there is nothing to keep and the
  /// record simply goes. A branch is the case worth being careful about —
  /// it is the only place that edit still exists.
  final Map<String, Object?>? branch;
}
