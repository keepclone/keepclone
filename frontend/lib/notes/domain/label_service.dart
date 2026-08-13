import 'package:uuid/uuid.dart';

import '../../core/transactor.dart';
import '../../core/util/name_order.dart';
import '../../sync/domain/record_gateway.dart';
import '../../sync/domain/record_kind.dart';
import '../data/label_repository.dart';
import 'label_entry.dart';
import 'label_index.dart';
import 'labels_snapshot.dart';
import 'note_service.dart';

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
///   user explicitly asked for. Even then this class writes no note row: it
///   hands each note to [NoteService], which is the funnel every other change
///   to a note goes through.
class LabelService {
  LabelService({
    required LabelRepository repository,
    required NoteService notes,
    required RecordGateway gateway,
    required Transactor transactor,
    Uuid? uuid,
  }) : _repository = repository,
       _notes = notes,
       _gateway = gateway,
       _transactor = transactor,
       _uuid = uuid ?? const Uuid();

  final LabelRepository _repository;

  /// The note half of this feature, for the one operation that reaches it.
  ///
  /// One-way: nothing in the note domain holds a [LabelService], which is why
  /// this can be a plain constructor argument rather than a binding.
  final NoteService _notes;

  final RecordGateway _gateway;
  final Transactor _transactor;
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
  ///
  /// **The marker and the stripping commit together.** Each half opens a
  /// transaction of its own, which is enough for either alone but not for a
  /// purge: a process ending between them would leave the label reading as
  /// gone while every note still carried an id resolving only to a marker,
  /// and nothing would ever come back to strip it. The two nest inside this
  /// one, so the purge either happens or does not.
  Future<void> purge(String id) async {
    final current = await index();
    final target = current.resolve(id);
    if (target == null) return;

    final strippable = {
      for (final entry in current.entries)
        if (current.resolve(entry.id)?.id == target.id) entry.id,
    };

    await _transactor.run(() async {
      await _write(PurgedLabel(id: target.id, updatedAt: DateTime.now()));
      await _stripFromNotes(strippable);
    });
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

  /// The whole set as the record it becomes.
  ///
  /// Every state included, and an empty set is still worth pushing: it is how
  /// the last label being trashed reaches a sibling. Dropping the trashed,
  /// merged and purged entries would let the merge on the other side
  /// resurrect them from a device holding an older copy.
  Future<LabelsSnapshot> snapshot() async => LabelsSnapshot({
    for (final entry in (await index()).entries) entry.id: entry,
  });

  /// Aliases away labels that ended up sharing a name, which happens when two
  /// devices created the same one offline.
  ///
  /// The older entry wins, ties broken by id, so every device reaches the
  /// same answer without talking to any other.
  ///
  /// Sharing a name means [namesMatch], the rule the picker reuses an id by.
  /// A pair this device created under an older, case-only rule -- "Straße"
  /// and "Strasse" -- is therefore collapsed by the next record to arrive,
  /// whatever that record contains: the pass reads the whole label set, not
  /// the entries the snapshot brought.
  Future<void> _collapseDuplicateNames() async {
    final active = (await index()).active;
    for (final group in _groupsSharingAName(active)) {
      final duplicates = group.toList()..sort(_oldestFirst);
      final winner = duplicates.first;
      for (final loser in duplicates.skip(1)) {
        await merge(loserId: loser.id, winnerId: winner.id);
      }
    }
  }

  /// The groups of two or more labels whose names match, from a list already
  /// in name order.
  ///
  /// One pass, because ordering and equality are one rule: labels that match
  /// cannot be separated by a label that does not, so a group ends where the
  /// next name stops matching ([LabelIndex.active] hands out that order).
  static List<List<ActiveLabel>> _groupsSharingAName(
    List<ActiveLabel> inNameOrder,
  ) {
    final groups = <List<ActiveLabel>>[];
    for (final label in inNameOrder) {
      final current = groups.lastOrNull;
      if (current != null && namesMatch(current.first.name, label.name)) {
        current.add(label);
      } else {
        groups.add([label]);
      }
    }
    return groups.where((group) => group.length > 1).toList();
  }

  /// Oldest first, ties broken by id: which of two labels sharing a name
  /// survives the collapse. Total on purpose -- two devices that disagreed
  /// about a tie would alias into each other and never settle.
  static int _oldestFirst(ActiveLabel a, ActiveLabel b) {
    final byTime = a.updatedAt.compareTo(b.updatedAt);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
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

  /// Writes one entry and says the label set is owed to the account.
  ///
  /// Every mutation goes through here so that "write the row, then publish"
  /// is one step rather than a pairing each caller has to remember -- and one
  /// transaction, so that a process ending between the two cannot leave a
  /// label nothing will ever push
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`). Where the set lives
  /// is resolved inside that transaction too, by the handler that owns the
  /// address, so an account never ends up with a label pointing at a record
  /// id no device kept.
  Future<void> _write(LabelEntry entry) {
    return _transactor.run(() async {
      await _repository.write(entry);
      await _gateway.markDirty(RecordKind.labels);
    });
  }

  /// Strips the ids from the notes carrying them and offers each of those
  /// notes to the note funnel, in one transaction for the same reason
  /// [_write] is -- [NoteService.touch] opens its own, which nests inside
  /// this one, so a purge is not N transactions.
  ///
  /// The one place this feature's label half reaches into its note half, and
  /// it reaches through the note service rather than around it: what a touched
  /// note owes the account is decided once, for every write, there. A note
  /// that no longer exists is one of them -- `note_labels` has no foreign key
  /// -- and the funnel queues nothing for a row it did not change.
  Future<void> _stripFromNotes(Set<String> labelIds) {
    return _transactor.run(() async {
      for (final noteId in await _repository.stripFromNotes(labelIds)) {
        await _notes.touch(noteId);
      }
    });
  }
}
