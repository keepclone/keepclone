import 'package:drift/drift.dart';

import '../domain/record_kind.dart';

/// The outgoing sync queue: whole records waiting to be pushed.
///
/// One queue for every kind. A note syncs as one snapshot carrying both its
/// halves (`doc/adr/0011-one-snapshot-per-note.md`), the label set syncs as
/// one record, and settings as another -- so a single queue is the only place
/// that decides when a version is worth taking.
///
/// Rows are never deleted, only flipped to `synced = true`: this is a durable
/// log, not a transient outbox.
///
/// [clientChangeId] is a UUID rather than the row id. The server keys
/// idempotency on it, and a UUID needs no device qualifier -- two devices
/// numbering their local rows from 1 was the only reason the old contract had
/// to carry a device id at all.
@DataClassName('RecordSnapshotRow')
class RecordSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get clientChangeId => text()();
  TextColumn get recordId => text()();
  TextColumn get contentJson => text()();

  /// Local only, and never sent -- the server must not learn what kind of
  /// thing it is storing. Kept here so the push path can tell which records
  /// keep only their newest version without re-parsing the payload.
  TextColumn get kind => textEnum<RecordKind>()();

  /// Local only, for queue ordering. Never sent: a per-write timestamp on
  /// the server is a precise activity timeline
  /// (`doc/adr/0012-blind-append-only-log.md`). The timestamps the UI needs
  /// travel inside [contentJson].
  DateTimeColumn get createdAt => dateTime()();
  BoolColumn get synced => boolean().withDefault(const Constant(false))();
}
