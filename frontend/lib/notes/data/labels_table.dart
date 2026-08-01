import 'package:drift/drift.dart';

import '../domain/label_entry.dart';

/// The account's labels, keyed by a stable id.
///
/// The id is the identity, not the name: a note stores label *ids*
/// (`notes.labelIdsJson`), so renaming a label is one small write rather than
/// a rewrite of every note carrying it
/// (`doc/adr/0018-records-on-the-wire.md`).
///
/// The whole table syncs as **one record** -- the labels record -- merged by
/// union on arrival rather than overwritten, so two devices creating labels
/// offline both keep theirs. That is why every row carries [updatedAt]: it is
/// what decides the merge, per entry.
///
/// Rows are never deleted. A label leaves through [state], not through a
/// `DELETE`, because the merge would resurrect it from any device holding an
/// older copy.
@DataClassName('LabelRow')
class Labels extends Table {
  TextColumn get id => text()();

  TextColumn get state => textEnum<LabelState>()();

  /// The visible name, for `active` and `trashed`; null once the entry is
  /// merged away or purged, which is exactly what "the name is gone" means.
  TextColumn get name => text().nullable()();

  /// The entry this one aliases, for `merged`; null otherwise.
  TextColumn get mergedInto => text().nullable()();

  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
