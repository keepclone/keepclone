import 'package:uuid/uuid.dart';

import '../../core/transactor.dart';
import '../../settings/domain/settings_service.dart';
import '../../sync/data/snapshot_queue.dart';
import '../../sync/domain/labels_snapshot.dart';
import '../data/label_repository.dart';
import 'label_entry.dart';
import 'label_index.dart';

/// The single funnel for label-domain state.
///
/// Labels are entities with stable ids, and the whole set syncs as one record
/// (`doc/adr/0018-records-on-the-wire.md`). Two consequences shape this
/// class:
///
/// - **A row is never deleted.** A label leaves through its state, because
///   the labels record merges by union and any device holding an older copy
///   would otherwise resurrect it.
/// - **Only a purge touches notes.** Renaming and trashing are one small
///   write here; stripping an id from every note is the price of a delete the
///   user explicitly asked for.
class LabelService {
  LabelService({
    required LabelRepository repository,
    required SnapshotQueue snapshots,
    required Transactor transactor,
    required SettingsService settings,
    Uuid? uuid,
  }) : _repository = repository,
       _snapshots = snapshots,
       _transactor = transactor,
       _settings = settings,
       _uuid = uuid ?? const Uuid();

  final LabelRepository _repository;
  final SnapshotQueue _snapshots;
  final Transactor _transactor;
  final SettingsService _settings;
  final Uuid _uuid;

  Stream<LabelIndex> watchIndex() => _repository.watchIndex();

  Future<LabelIndex> index() => _repository.index();

  /// Creates a label, or returns null when the name is already in use.
  ///
  /// A name matching a trashed label restores that entry rather than minting
  /// a second one: from the user's side it is the same label coming back,
  /// with the notes that carried it.
  Future<String?> create(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;

    final existing = (await index()).findByName(trimmed);
    return switch (existing) {
      ActiveLabel() => null,
      TrashedLabel(:final id) => await _restoreAs(id: id, name: trimmed),
      _ => await _insert(trimmed),
    };
  }

  /// The id to attach to a note for a typed name, creating the label if this
  /// is the first time anyone has used it.
  Future<String> idForName(String name) async {
    final trimmed = name.trim();
    final existing = (await index()).findByName(trimmed);
    return switch (existing) {
      ActiveLabel(:final id) => id,
      TrashedLabel(:final id) => await _restoreAs(id: id, name: trimmed),
      _ => await _insert(trimmed),
    };
  }

  /// Renames a label. One write: notes reference it by id.
  ///
  /// Returns false when another label already answers to the new name.
  Future<bool> rename({required String id, required String name}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;

    final clash = (await index()).findByName(trimmed);
    if (clash != null && clash.id != id) return false;

    await _write(ActiveLabel(id: id, updatedAt: DateTime.now(), name: trimmed));
    return true;
  }

  /// Moves a label to the trash: hidden everywhere, and no note touched.
  ///
  /// Reversible precisely because the notes still carry the id -- they simply
  /// stop resolving to anything showable.
  Future<void> trash(String id) async {
    final entry = (await index()).resolve(id);
    if (entry is! ActiveLabel) return;
    await _write(
      TrashedLabel(id: entry.id, updatedAt: DateTime.now(), name: entry.name),
    );
  }

  Future<void> restore(String id) async {
    final entry = (await index()).resolve(id);
    if (entry is! TrashedLabel) return;
    await _write(
      ActiveLabel(id: entry.id, updatedAt: DateTime.now(), name: entry.name),
    );
  }

  /// Deletes a label for good: the name goes, and the id is stripped from
  /// every note carrying it.
  ///
  /// The entry itself stays as a bare `purged` marker so that a note on a
  /// device which has not caught up still resolves. Aliases pointing at it
  /// are stripped from notes too, so nothing is left dangling.
  Future<void> purge(String id) async {
    final current = await index();
    final target = current.resolve(id);
    if (target == null) return;

    final strippable = {
      for (final entry in current.entries)
        if (current.resolve(entry.id)?.id == target.id) entry.id,
    };

    await _write(PurgedLabel(id: target.id, updatedAt: DateTime.now()));
    await _stripFromNotes(strippable);
  }

  /// Makes [loserId] an alias for [winnerId].
  ///
  /// Notes are deliberately not rewritten: resolution follows the chain, and
  /// rewriting every note referencing the loser would be an n+1 write for a
  /// cosmetic gain.
  Future<void> merge({
    required String loserId,
    required String winnerId,
  }) async {
    if (loserId == winnerId) return;
    await _write(
      MergedLabel(id: loserId, updatedAt: DateTime.now(), into: winnerId),
    );
  }

  /// Applies the labels record from another device.
  ///
  /// **Union by id, last-write-wins per entry** -- the one record in this
  /// system that is merged rather than overwritten. Overwriting would lose a
  /// label created concurrently elsewhere, and the loss would be silent.
  ///
  /// Nothing here is normalised and nothing is queued, with one deliberate
  /// exception: two entries left sharing a visible name are collapsed into an
  /// alias, because that duplicate is exactly what the alias mechanism exists
  /// to remove. Every device picks the same winner, so it settles after one
  /// round rather than ping-ponging.
  Future<void> applyRemote(LabelsSnapshot snapshot) async {
    final merged = mergeLabelEntries({
      for (final entry in (await index()).entries) entry.id: entry,
    }, snapshot.entries);

    await _repository.writeAll(merged.values);
    await _collapseDuplicateNames();
  }

  /// Queues the label set as it stands, without changing it.
  ///
  /// Used when the account's labels record has moved: this device's entries
  /// are still only in the record it was writing to, and pushing them to the
  /// new one is what merges the two sets back together.
  Future<void> scheduleFullPush() async =>
      _snapshots.scheduleLabels(await _settings.labelsRecordId());

  /// Aliases away labels that ended up sharing a name, which happens when two
  /// devices created the same one offline.
  ///
  /// The older entry wins, ties broken by id, so every device reaches the
  /// same answer without talking to any other.
  Future<void> _collapseDuplicateNames() async {
    final byName = <String, List<ActiveLabel>>{};
    for (final entry in (await index()).active) {
      byName.putIfAbsent(entry.name.toLowerCase(), () => []).add(entry);
    }

    for (final duplicates in byName.values) {
      if (duplicates.length < 2) continue;
      duplicates.sort((a, b) {
        final byTime = a.updatedAt.compareTo(b.updatedAt);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
      final winner = duplicates.first;
      for (final loser in duplicates.skip(1)) {
        await merge(loserId: loser.id, winnerId: winner.id);
      }
    }
  }

  Future<String> _insert(String name) async {
    final id = _uuid.v4();
    await _write(ActiveLabel(id: id, updatedAt: DateTime.now(), name: name));
    return id;
  }

  Future<String> _restoreAs({required String id, required String name}) async {
    await _write(ActiveLabel(id: id, updatedAt: DateTime.now(), name: name));
    return id;
  }

  /// Writes one entry and queues the label set for sync.
  ///
  /// Every mutation goes through here so that "write the row, then queue" is
  /// one step rather than a pairing each caller has to remember -- and one
  /// transaction, so that a process ending between the two cannot leave a
  /// label nothing will ever push
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`). Minting the record
  /// id joins that transaction too, so an account never ends up with a label
  /// pointing at a record id no device kept.
  Future<void> _write(LabelEntry entry) {
    return _transactor.run(() async {
      await _repository.write(entry);
      await _snapshots.scheduleLabels(await _settings.labelsRecordId());
    });
  }

  /// Strips the ids from the notes carrying them and queues each note that
  /// changed, in one transaction for the same reason [_write] is.
  Future<void> _stripFromNotes(Set<String> labelIds) {
    return _transactor.run(() async {
      for (final noteId in await _repository.stripFromNotes(labelIds)) {
        await _snapshots.scheduleNote(noteId);
      }
    });
  }
}
