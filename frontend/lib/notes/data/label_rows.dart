import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../domain/label_entry.dart';

/// Translation between a `labels` row and a [LabelEntry].
///
/// Shared by `LabelRepository`, which owns the table, and `SnapshotQueue`,
/// which assembles the labels record from it at flush time. Kept in one place
/// so the two can never disagree about what a row means.
LabelEntry labelEntryFromRow(LabelRow row) {
  return switch (row.state) {
    LabelState.active => ActiveLabel(
      id: row.id,
      updatedAt: row.updatedAt,
      name: row.name ?? '',
    ),
    LabelState.trashed => TrashedLabel(
      id: row.id,
      updatedAt: row.updatedAt,
      name: row.name ?? '',
    ),
    LabelState.merged => MergedLabel(
      id: row.id,
      updatedAt: row.updatedAt,
      into: row.mergedInto ?? row.id,
    ),
    LabelState.purged => PurgedLabel(id: row.id, updatedAt: row.updatedAt),
  };
}

LabelsCompanion labelRowOf(LabelEntry entry) {
  return LabelsCompanion.insert(
    id: entry.id,
    state: entry.state,
    updatedAt: entry.updatedAt,
    name: Value(switch (entry) {
      ActiveLabel(:final name) => name,
      TrashedLabel(:final name) => name,
      MergedLabel() || PurgedLabel() => null,
    }),
    mergedInto: Value(switch (entry) {
      MergedLabel(:final into) => into,
      ActiveLabel() || TrashedLabel() || PurgedLabel() => null,
    }),
  );
}
