import 'package:keepclone/sync/domain/record_handler.dart';

import '../../sync/domain/deleted_record.dart';
import '../../sync/domain/fork_outcome.dart';
import '../../sync/domain/record_fetch.dart';
import '../../sync/domain/record_kind.dart';
import '../../sync/domain/record_payload.dart';
import '../../sync/domain/sync_severity.dart';
import 'note_attachment.dart';
import 'note_service.dart';
import 'note_snapshot.dart';

/// How a note crosses the wire
/// (`doc/adr/0023-records-route-to-their-domain.md`).
///
/// The only kind with one record per thing rather than one per account, which
/// is why it is the only one that needs a subject to address.
class NoteRecordHandler extends RecordHandler<NoteSnapshot> {
  NoteRecordHandler({required NoteService notes}) : _notes = notes;

  final NoteService _notes;

  @override
  RecordKind get kind => RecordKind.note;

  /// A note's payload has had one shape, so its decoder reads the first
  /// generation and nothing later has been minted to read.
  @override
  int get supportedGeneration => 1;

  @override
  Set<String> get payloadFields => const {
    'title',
    'pinned',
    'archived',
    'colour',
    'label_ids',
    'created_at',
    'updated_at',
    'rank',
    'trashed_at',
    'forked_from',
    'copy_cause',
    'attachments',
    'document',
  };

  /// A held note costs the account one note: it is stale, or the edit of it
  /// is undelivered. Every other note keeps working, and so does everything
  /// that is not a note.
  @override
  SyncSeverity get holdSeverity => SyncSeverity.local;

  /// Every version of a note is retained: history is a feature notes have
  /// and the other three records do not
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  @override
  bool get keepsOnlyNewestVersion => false;

  /// A note's record id is its own id.
  ///
  /// Nothing has to be looked up, which is why notes are absent from the
  /// settings pointer map: an id a device already holds needs no pointer
  /// (`doc/adr/0018-records-on-the-wire.md`).
  @override
  Future<String> addressOf(String? subject) async {
    if (subject == null) {
      throw StateError(
        'a note record is addressed by the note it holds, and none was named',
      );
    }
    return subject;
  }

  /// The cursor scan is how a device gets its notes: there is one record per
  /// note rather than one per account, so there is no single address a
  /// prioritised fetch could ask for.
  @override
  RecordFetch get fetchedWhen => RecordFetch.withTheCursorScan;

  /// None, for the same reason.
  @override
  Future<String?> knownAddress() async => null;

  /// Holds a version arriving for a note somebody is typing into, and every
  /// later version of that note until the hold is released.
  ///
  /// The one kind that does, and the reason is that it is the one kind with
  /// a live writer: `EditorSession` keeps writing the note's rows for as
  /// long as its screen is open
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  @override
  Future<bool> heldInstead(
    String recordId,
    Map<String, Object?> json, {
    String? supersedes,
  }) => _notes.holdIfEditing(recordId, json, supersedes: supersedes);

  @override
  Future<bool> isFrozen(String recordId) => _notes.isHolding(recordId);

  /// Which of [ciphertextHashes] some note on this device names, trashed
  /// notes and held versions included.
  ///
  /// The only kind that names any, which is why the hook defaults to none.
  /// A trashed note counts because it is restorable, and its picture has to
  /// be on the account when it comes back. A held version counts because it
  /// is what the note becomes once its editor closes
  /// ([NoteService.namedAmong]).
  @override
  Future<Set<String>> addressesNamedAmong(Set<String> ciphertextHashes) =>
      _notes.namedAmong(ciphertextHashes);

  /// Which note names each of [ciphertextHashes], exactly, because an
  /// attachment belongs to one note ([NoteService.notesNamingAmong]).
  @override
  Future<Map<String, Set<String>>> recordsNamingAmong(
    Set<String> ciphertextHashes,
  ) => _notes.notesNamingAmong(ciphertextHashes);

  /// Every address a note on this device names, the most recently updated
  /// note's first ([NoteService.addressesNamed]).
  @override
  Future<List<String>> addressesNamed() => _notes.addressesNamed();

  /// The addresses the note's `attachments` list names.
  ///
  /// The only kind that names any, which is why the hook defaults to none.
  ///
  /// **Read defensively, unlike [jsonToPayload].** An entry the reader
  /// would refuse contributes nothing here rather than raising: this runs
  /// over every queued row at launch, and a throw there would stop the pass
  /// for records that have nothing wrong with them. A payload that
  /// malformed is held by the reader anyway, with a reason that says so
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
  @override
  Set<String> blobsIn(Map<String, Object?> json) =>
      NoteAttachment.addressesIn(json['attachments']);

  /// Keeps both sides: the account's version stays the note, and the edit
  /// that was based on the version it replaced becomes a copy.
  ///
  /// The one kind where a stale-based version is a blind overwrite of
  /// someone's text, and the only one that has somewhere to put the loser --
  /// a note is a whole snapshot, so the copy functions on its own
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  @override
  Future<ForkOutcome> resolveFork(
    String recordId,
    Map<String, Object?> json,
  ) async {
    final basedOn = parentChangeIdIn(json);
    if (basedOn == null) {
      throw StateError(
        'note $recordId was resolved as a fork with no parent. A first '
        'version is a root and cannot conflict, so reaching this means the '
        'fork rule was applied to a row it does not describe '
        '(doc/adr/0027-fork-detection-and-resolution.md)',
      );
    }
    await _notes.keepBoth(recordId, jsonToPayload(json), basedOn: basedOn);
    return ForkOutcome.resolved;
  }

  /// The forked edit naming attachments of its own, before the transaction
  /// [resolveFork] runs in.
  ///
  /// The copy must not name an address the note it forked off still names
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §4), and
  /// sealing a picture again is the slow part of that, so it is done here.
  /// [NoteService.attachmentsForForkCopy] says which pictures.
  @override
  Future<Map<String, Object?>> prepareFork(
    String recordId,
    Map<String, Object?> json,
  ) async {
    final forked = NoteAttachment.listFromJson(json['attachments']);
    if (forked.isEmpty) return json;
    final own = await _notes.attachmentsForForkCopy(recordId, forked);
    return _naming(json, own);
  }

  /// Lets go of the notes the account deleted while this device was signed
  /// out, keeping what it never delivered for them as notes of their own.
  ///
  /// The one kind this is ever asked of, and for the same reason it is the
  /// only kind with [purgeable]: a note is the only record the account drops
  /// outright, so it is the only one whose absence from a complete re-read is
  /// a deletion (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  @override
  Future<List<String>> resolveDeleted(List<DeletedRecord> deleted) =>
      _notes.resolveDeleted(deleted);

  /// The deleted notes as [resolveDeleted] should keep them, before the
  /// transaction it runs in.
  ///
  /// **An edit that is itself a trashing loses its branch**, so no copy is
  /// made of it: the account deleted the note and the edit agrees, and a copy
  /// would be a note in the trash nobody asked to see again. Every other
  /// branch names attachments of its own
  /// ([NoteService.attachmentsForRestoredCopy]).
  @override
  Future<List<DeletedRecord>> prepareDeleted(
    List<DeletedRecord> deleted,
  ) async => [for (final record in deleted) await _preparedRestore(record)];

  Future<DeletedRecord> _preparedRestore(DeletedRecord record) async {
    final branch = record.branch;
    if (branch == null) return record;
    if (jsonToPayload(branch).trashedAt != null) {
      return DeletedRecord(recordId: record.recordId, basedOn: record.basedOn);
    }
    final edit = NoteAttachment.listFromJson(branch['attachments']);
    if (edit.isEmpty) return record;
    return DeletedRecord(
      recordId: record.recordId,
      basedOn: record.basedOn,
      branch: _naming(branch, await _notes.attachmentsForRestoredCopy(edit)),
    );
  }

  /// [json] naming [attachments] instead of what it named, and otherwise as
  /// it was, envelope included.
  ///
  /// An empty list leaves no key, the way [NoteSnapshot.toJson] writes one.
  Map<String, Object?> _naming(
    Map<String, Object?> json,
    List<NoteAttachment> attachments,
  ) => {
    for (final field in json.entries)
      if (field.key != 'attachments') field.key: field.value,
    if (attachments.isNotEmpty)
      'attachments': [for (final each in attachments) each.toJson()],
  };

  /// The only kind with records that outlive their usefulness: a note whose
  /// time in the trash has run out. What "run out" means is the notes
  /// domain's, and sync never learns it.
  @override
  Future<List<String>> purgeable() => _notes.trashedPastWindow();

  @override
  Future<void> forget(String recordId) => _notes.forget(recordId);

  @override
  Map<String, Object?> payloadToJson(NoteSnapshot payload) => payload.toJson();

  @override
  NoteSnapshot jsonToPayload(Map<String, Object?> json) =>
      NoteSnapshot.fromJson(json);
}
