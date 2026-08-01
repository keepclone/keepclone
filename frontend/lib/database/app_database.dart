import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../notes/data/documents_table.dart';
import '../notes/data/labels_table.dart';
import '../core/database/key_value_table.dart';
import '../sync/data/note_snapshots_table.dart';
import '../notes/data/notes_table.dart';
import '../sync/data/sync_metadata_table.dart';

part '../_gen/database/app_database.g.dart';

/// The single local persistence layer (architecture.md: "the local database
/// is the source from which the UI reads"). Repositories built on top of
/// this are the only place business logic touches the database directly.
@DriftDatabase(
  tables: [
    Notes,
    Documents,
    Labels,
    NoteSnapshots,
    SyncMetadataEntries,
    KeyValueEntries,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (migrator, from, to) async {
      if (from < 2) {
        // v2 switched the document sync queue from AppFlowy transactions to
        // whole-document snapshots. Queued transactions cannot be converted
        // into snapshots, so the pending queue was dropped rather than
        // migrated -- the materialized rows still hold the current content.
        await migrator.deleteTable('document_changes');
      }
      if (from < 3) {
        // v3 collapses the two queues into one whole-note snapshot queue.
        // Pending rows are dropped rather than converted: a queued Note
        // change carries a field delta and a queued Document change carries
        // only the body, so neither can be turned into a whole-note
        // snapshot without inventing the other half. Nothing is lost -- the
        // materialized `notes` and `documents` rows are untouched, and the
        // next edit to a note snapshots all of it.
        await migrator.deleteTable('note_changes');
        await migrator.deleteTable('document_changes');
        await migrator.createTable(noteSnapshots);
        await migrator.addColumn(notes, notes.rank);
        await migrator.addColumn(notes, notes.trashed);
      }
      if (from < 4) {
        // v4 promotes labels from strings-on-notes to entities, so an empty
        // label can exist. Seed from what notes already carry, or every
        // existing label would vanish from the drawer until its note was
        // next edited.
        await migrator.createTable(labels);
        await _seedLabelsFromNotes();
      }
    },
  );

  /// Collects the distinct labels already present on notes.
  ///
  /// Parsed in Dart rather than SQL because `labelsJson` is a JSON array and
  /// this must not depend on the JSON1 extension being compiled in.
  Future<void> _seedLabelsFromNotes() async {
    final rows = await select(notes).get();
    final seen = <String>{};
    for (final row in rows) {
      for (final label in (jsonDecode(row.labelsJson) as List).cast<String>()) {
        if (label.trim().isEmpty || !seen.add(label)) continue;
        await into(labels).insert(
          LabelsCompanion.insert(name: label, createdAt: row.createdAt),
          mode: InsertMode.insertOrIgnore,
        );
      }
    }
  }

  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      final directory = await getApplicationSupportDirectory();
      final file = File(p.join(directory.path, 'keepclone.sqlite'));
      return NativeDatabase.createInBackground(file);
    });
  }
}
