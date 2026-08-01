import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../notes/data/documents_table.dart';
import '../notes/data/labels_table.dart';
import '../notes/data/note_labels_table.dart';
// The enums behind `textEnum` columns. Imported here rather than only in the
// table files because the generated code is a `part` of this library, and a
// part sees only what its parent imports.
import '../notes/domain/label_entry.dart';
import '../sync/domain/record_kind.dart';
import '../core/database/key_value_table.dart';
import '../settings/data/settings_table.dart';
import '../sync/data/record_snapshots_table.dart';
import '../sync/data/record_versions_table.dart';
import '../notes/data/notes_table.dart';

part '../_gen/database/app_database.g.dart';

/// The single local persistence layer (architecture.md: "the local database
/// is the source from which the UI reads"). Repositories built on top of
/// this are the only place business logic touches the database directly.
@DriftDatabase(
  tables: [
    Notes,
    Documents,
    Labels,
    NoteLabels,
    Settings,
    RecordSnapshots,
    RecordVersions,
    KeyValueEntries,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  /// One version, deliberately.
  ///
  /// This had grown a chain of upgrade steps describing shapes no
  /// installation ever shipped. With no production data to preserve they
  /// were folded away, so the schema reads as a design rather than as the
  /// history of one. Add a real migration the moment there is an install
  /// worth migrating.
  @override
  int get schemaVersion => 1;

  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      final directory = await getApplicationSupportDirectory();
      final file = File(p.join(directory.path, 'keepclone.sqlite'));
      return NativeDatabase.createInBackground(file);
    });
  }
}
