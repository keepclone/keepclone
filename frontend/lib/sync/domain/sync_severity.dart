/// What a hold on a record costs the account
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6,
/// `doc/adr/0028-outbox-gate.md` §6).
///
/// Declared by the domain that owns the kind, because what a hold costs is
/// exactly what the sync layer does not know: a held devices record can block
/// enrolling another device, a held labels record only makes chips stale.
/// How loudly to say so is the shell's, and it says it as the colour of the
/// attention state.
///
/// Two levels, because every kind in this app lands in one of them. A third
/// is cheap to add later — the switches over this are exhaustive, so the
/// compiler names every site — while splitting it per direction is not.
enum SyncSeverity {
  /// One record of the user's is stale, or one edit of theirs is
  /// undelivered. Nothing else stops working.
  local,

  /// The account's own state is stuck: the pointers other records live
  /// inside, or the set that says which devices may join.
  systemic,
}
