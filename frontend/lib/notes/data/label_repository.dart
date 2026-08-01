import 'dart:convert';

import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../../sync/data/snapshot_queue.dart';

/// The single funnel for label-domain state.
///
/// Renaming and deleting a label rewrite every note that carries it, so this
/// owns those cascades rather than leaving each caller to remember them --
/// and it queues a snapshot per touched note, because a note's labels sync
/// inside the note itself.
class LabelRepository {
  LabelRepository(this._db, this._snapshots);

  final AppDatabase _db;
  final SnapshotQueue _snapshots;

  Stream<List<String>> watchLabels() {
    final query = _db.select(_db.labels)
      ..orderBy([(t) => OrderingTerm.asc(t.name)]);
    return query.watch().map(
      (rows) => rows.map((row) => row.name).toList(growable: false),
    );
  }

  Future<List<String>> allLabels() async {
    final rows =
        await (_db.select(_db.labels)
              ..orderBy([(t) => OrderingTerm.asc(t.name)]))
            .get();
    return rows.map((row) => row.name).toList(growable: false);
  }

  /// Creates a label, or does nothing when it already exists.
  ///
  /// Returns whether the name was free -- the caller uses that to tell the
  /// user their new label collided rather than silently doing nothing.
  Future<bool> create(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final existing = await (_db.select(
      _db.labels,
    )..where((t) => t.name.equals(trimmed))).getSingleOrNull();
    if (existing != null) return false;
    await _register(trimmed);
    return true;
  }

  /// Records labels observed elsewhere, e.g. on a note pulled from another
  /// device, so the list heals without a label ever syncing on its own.
  Future<void> registerAll(Iterable<String> names) async {
    for (final name in names) {
      final trimmed = name.trim();
      if (trimmed.isNotEmpty) await _register(trimmed);
    }
  }

  Future<void> _register(String name) => _db
      .into(_db.labels)
      .insert(
        LabelsCompanion.insert(name: name, createdAt: DateTime.now()),
        mode: InsertMode.insertOrIgnore,
      );

  /// Renames a label everywhere it appears.
  ///
  /// A note already carrying [to] does not end up with it twice.
  Future<bool> rename(String from, String to) async {
    final trimmed = to.trim();
    if (trimmed.isEmpty || trimmed == from) return false;

    final clash = await (_db.select(
      _db.labels,
    )..where((t) => t.name.equals(trimmed))).getSingleOrNull();
    if (clash != null) return false;

    await _register(trimmed);
    await (_db.delete(_db.labels)..where((t) => t.name.equals(from))).go();
    await _rewriteNotes(from, replacement: trimmed);
    return true;
  }

  /// Deletes a label and strips it from every note carrying it.
  Future<void> delete(String name) async {
    await (_db.delete(_db.labels)..where((t) => t.name.equals(name))).go();
    await _rewriteNotes(name, replacement: null);
  }

  /// Rewrites [target] on every note, replacing or removing it.
  ///
  /// Done in Dart rather than SQL because `labelsJson` is a JSON array: a
  /// `LIKE` would match "work" inside "homework" and quietly corrupt notes.
  Future<void> _rewriteNotes(String target, {required String? replacement}) async {
    final rows = await _db.select(_db.notes).get();
    for (final row in rows) {
      final labels = (jsonDecode(row.labelsJson) as List).cast<String>();
      if (!labels.contains(target)) continue;

      final rewritten = <String>[];
      for (final label in labels) {
        final next = label == target ? replacement : label;
        if (next != null && !rewritten.contains(next)) rewritten.add(next);
      }

      await (_db.update(_db.notes)..where((t) => t.id.equals(row.id))).write(
        NotesCompanion(
          labelsJson: Value(jsonEncode(rewritten)),
          updatedAt: Value(DateTime.now()),
        ),
      );
      _snapshots.schedule(row.id);
    }
  }
}
