import 'package:drift/drift.dart';

import '../auth/data/device_names_table.dart';
import '../notes/data/documents_table.dart';
import '../notes/data/held_note_versions_table.dart';
import '../notes/data/labels_table.dart';
import '../notes/data/note_attachments_table.dart';
import '../notes/data/note_labels_table.dart';
import '../notes/data/note_purge_requests_table.dart';
// The enums behind `textEnum` columns. Imported here rather than only in the
// table files because the generated code is a `part` of this library, and a
// part sees only what its parent imports.
import '../notes/domain/label_entry.dart';
import '../sync/domain/outbox_hold.dart';
import '../sync/domain/record_kind.dart';
import '../core/database/key_value_table.dart';
import '../settings/data/settings_table.dart';
import '../sync/data/applied_record_formats_table.dart';
import '../sync/data/blob_contents_table.dart';
import '../sync/data/blobs_table.dart';
import '../sync/data/pending_blob_deletes_table.dart';
import '../sync/data/record_heads_table.dart';
import '../sync/data/record_snapshots_table.dart';
import '../sync/data/pending_snapshot_purges_table.dart';
import '../sync/data/quarantined_records_table.dart';
import '../sync/data/scheduled_snapshots_table.dart';
import '../notes/data/notes_table.dart';

part '../_gen/database/app_database.g.dart';

/// The single local persistence layer: the UI reads from here, never from
/// the network. Repositories built on top of this are the only place
/// business logic touches the database directly.
@DriftDatabase(
  tables: [
    Notes,
    Documents,
    HeldNoteVersions,
    Labels,
    NoteLabels,
    NoteAttachments,
    NotePurgeRequests,
    Settings,
    RecordSnapshots,
    RecordHeads,
    AppliedRecordFormats,
    Blobs,
    BlobContents,
    PendingBlobDeletes,
    PendingSnapshotPurges,
    QuarantinedRecords,
    ScheduledSnapshots,
    KeyValueEntries,
    DeviceNames,
  ],
)
class AppDatabase extends _$AppDatabase {
  /// The executor is required, and that is the point: where this database
  /// actually lives is a platform question, and a browser has neither a
  /// filesystem to resolve nor the `dart:ffi` that resolving one drags in
  /// (`doc/adr/0037-web-is-a-supported-target.md`). The composition root
  /// answers it once, through `platform_storage.dart`; a default here would
  /// be that answer smuggled back in, where the compiler could not see it.
  AppDatabase(super.executor);

  /// One version, deliberately.
  ///
  /// This had grown a chain of upgrade steps describing shapes no
  /// installation ever shipped. With no production data to preserve they
  /// were folded away, so the schema reads as a design rather than as the
  /// history of one. Add a real migration the moment there is an install
  /// worth migrating.
  @override
  int get schemaVersion => 1;

  /// Removes everything the signed-in account owns, keeping only what
  /// describes this installation.
  ///
  /// Used when signing out, and when a different account enrols on a device
  /// that still holds the previous one's data. The device-scoped key/value
  /// rows are deliberately preserved: they name the installation rather than
  /// the account, so keeping the device id means re-enrolling updates the
  /// existing server row instead of leaving an orphan behind, and keeping the
  /// theme means signing out does not undo a choice about this screen
  /// (`core/database/key_value_table.dart`).
  Future<void> clearAccountData() async {
    await transaction(() async {
      final kept = await (select(
        keyValueEntries,
      )..where((t) => t.key.isIn(deviceScopedKeys))).get();

      for (final table in allTables) {
        await delete(table).go();
      }

      for (final row in kept) {
        await into(keyValueEntries).insert(row);
      }
    });
  }
}
