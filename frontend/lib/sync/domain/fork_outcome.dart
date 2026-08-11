/// What becomes of a queued row whose parent is no longer its record's head.
///
/// The domain that owns the kind decides, because what a fork *costs*
/// differs per kind and sync knows none of it: a note keeps both sides, a
/// set that merges by union rebuilds itself, and a record of write-once
/// fields has nothing to lose (`doc/adr/0027-fork-detection-and-resolution.md`).
enum ForkOutcome {
  /// The domain has taken the row's content somewhere safe, so the row
  /// itself is dropped rather than pushed. Notes materialize a conflict
  /// copy; the merged kinds queue a freshly assembled payload.
  resolved,

  /// The row goes out unchanged. Reserved for a kind where a stale-based
  /// version is harmless, and stated per kind rather than defaulted.
  pushAnyway,
}
