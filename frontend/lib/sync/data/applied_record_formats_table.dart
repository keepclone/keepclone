import 'package:drift/drift.dart';

/// What the newest version this device applied said about its format, kept
/// for the two things a later write of the same record needs
/// (`doc/adr/0026-payload-format-versioning.md`).
///
/// **Sparse on purpose: a row exists only where there is something to
/// remember.** Most records are written and read by the same generation and
/// leave nothing behind, so a row per record would be a second copy of the
/// account with nothing in it. A version that clears the entry deletes the
/// row rather than writing an empty one, which keeps "there is a row" a fact
/// rather than a default.
///
/// **Not a frozen flag.** [minWrite] is kept as the number the writer
/// declared, so the freeze it implies lifts by comparison the moment an
/// upgrade raises what this build supports — without the record having to
/// arrive a second time to say so.
@DataClassName('AppliedRecordFormatRow')
class AppliedRecordFormats extends Table {
  TextColumn get recordId => text()();

  /// The oldest generation the writer said may edit this record and push the
  /// result. Above what this build supports, the record's queued rows are
  /// held back.
  IntColumn get minWrite => integer()();

  /// The payload fields the owning domain did not understand, as a JSON
  /// object.
  ///
  /// Written back into the next payload assembled for this record, so a
  /// newer writer's additions survive an edit made here
  /// (`doc/adr/0026-payload-format-versioning.md` §3). Sealed with everything
  /// else on the way out; while it is here it is ordinary local content, and
  /// the local database is the thing being encrypted by `F036`.
  TextColumn get unknownFields => text()();

  @override
  Set<Column> get primaryKey => {recordId};
}
