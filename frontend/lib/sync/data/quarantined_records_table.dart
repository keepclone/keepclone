import 'package:drift/drift.dart';

import '../domain/record_kind.dart';

/// A version this device pulled and could not apply, kept until it can
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
///
/// **One row per version, not per record.** A merged kind's intermediate
/// version can carry entries its successor does not, so keeping only the
/// newest would drop them on replay. That is what separates this from
/// `held_note_versions`, which holds one row per note because a note is a
/// whole snapshot (`doc/adr/0030-versions-arriving-under-a-live-editor.md`)
/// -- two holds with opposite rules, and collapsing them is a bug.
///
/// The row is sync's own. What a hold *means* -- whether it is repairable,
/// how loudly to say so -- belongs to the domain that owns the record, and
/// at the decode boundary there is no such domain yet: the kind is inside
/// the payload that would not open.
@DataClassName('QuarantinedRecordRow')
class QuarantinedRecords extends Table {
  /// The version's sequence. Unique across the account's log, and the order
  /// a record's held chain is replayed in.
  IntColumn get seq => integer()();

  TextColumn get recordId => text()();

  /// Null when the hold happened before anything could say what the record
  /// is, which is every hold at the decode boundary.
  TextColumn get kind => textEnum<RecordKind>().nullable()();

  TextColumn get clientChangeId => text()();

  /// The payload exactly as it came off the wire, still sealed.
  ///
  /// Stored rather than re-fetched: the cursor has already moved past this
  /// version, and `records:fetch` answers with a record's *newest* version,
  /// so a marker would lose everything between.
  TextColumn get envelope => text()();

  /// Why it could not be applied -- a constant from
  /// `sync/domain/unreadable_record.dart`, never a message. The messages
  /// quote the payload.
  TextColumn get errorType => text()();

  /// The build that could not read it, which is what makes "ship a fix and
  /// it heals itself" auditable after the fact.
  TextColumn get failedInAppVersion => text()();

  @override
  Set<Column> get primaryKey => {seq};
}
