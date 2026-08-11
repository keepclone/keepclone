/// The newest version of one record that this device knows the server holds.
///
/// [clientChangeId] is what a payload's parent is compared against, and
/// [seq] is what says whether an arriving version is newer than this one --
/// a record fetched by id lands outside cursor order, so "newer" cannot be
/// read from arrival (`doc/adr/0027-fork-detection-and-resolution.md`).
class RecordHead {
  const RecordHead({required this.seq, required this.clientChangeId});

  final int seq;
  final String clientChangeId;
}
