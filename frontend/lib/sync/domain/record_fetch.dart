/// When a device fetches a record of some kind, relative to its first cursor
/// scan (`doc/adr/0018-records-on-the-wire.md`).
///
/// Every handler answers this, and none of them may decline: the question is
/// asked at the one moment a domain joins record-based sync, because that is
/// the only moment anyone is thinking about it. A domain added in a year
/// cannot acquire the wrong answer by omission.
///
/// The *order* between the first two is not in these values — it is stated
/// once, in `AccountBootstrap`. What a value says is only which of the two
/// steps a kind belongs to, which is a fact about that domain.
enum RecordFetch {
  /// The account's entry point: the record whose address is derived from the
  /// account's keys, so a device that has only just enrolled can ask for it
  /// knowing nothing else.
  ///
  /// Exactly one kind is this, asserted at composition. Every other address
  /// lives inside it.
  accountEntryPoint,

  /// Named by the entry point, and so unreachable until that has been
  /// applied — but wanted before the shell renders, which is what makes it
  /// worth a fetch of its own rather than waiting for the cursor scan.
  afterEntryPoint,

  /// Not fetched up front at all; the ordinary cursor scan brings it.
  ///
  /// The right answer for any kind with one record per *thing* rather than
  /// one per account: there is no single address to prioritise, and asking
  /// for them all is the scan.
  withTheCursorScan,
}
