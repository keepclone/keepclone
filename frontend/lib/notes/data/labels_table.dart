import 'package:drift/drift.dart';

/// The account's labels, as entities rather than as strings scattered across
/// notes.
///
/// A note still stores its own labels in `notes.labelsJson` -- that is what
/// syncs, inside the note's snapshot. This table exists because a label can
/// outlive its notes: Keep lets you create an empty label, rename one, and
/// delete one, none of which a derived-from-notes list can express.
///
/// [name] is the identity, matching how Keep behaves: renaming a label
/// rewrites every note carrying it, rather than notes pointing at an id.
///
/// **Not synced yet.** Labels are account-scoped and the wire model is
/// note-scoped, so a label with no notes stays on the device that made it.
/// Labels that are *in use* travel inside note snapshots and are registered
/// here on arrival, so the list is self-healing for everything except empty
/// labels. Giving them a real home on the wire needs an ADR.
@DataClassName('LabelRow')
class Labels extends Table {
  TextColumn get name => text()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {name};
}
