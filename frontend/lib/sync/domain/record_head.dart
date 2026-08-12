import 'record_kind.dart';

/// The newest version of one record that this device knows the server holds.
///
/// [clientChangeId] is what a payload's parent is compared against, and
/// [seq] is what says whether an arriving version is newer than this one --
/// a record fetched by id lands outside cursor order, so "newer" cannot be
/// read from arrival (`doc/adr/0027-fork-detection-and-resolution.md`).
///
/// [recordId] and [kind] are what make the *set* of these readable as a
/// statement about the account: these are the records the server had, so a
/// complete re-read that does not mention one says it is gone, and the kind
/// says whom to ask about that
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
class RecordHead {
  const RecordHead({
    required this.recordId,
    required this.kind,
    required this.seq,
    required this.clientChangeId,
  });

  final String recordId;
  final RecordKind kind;
  final int seq;
  final String clientChangeId;
}
