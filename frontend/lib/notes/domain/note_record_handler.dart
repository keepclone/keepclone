import 'package:keepclone/sync/domain/record_handler.dart';

import '../../sync/domain/record_fetch.dart';
import '../../sync/domain/record_kind.dart';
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

  /// The only kind with records that outlive their usefulness: a note whose
  /// time in the trash has run out. What "run out" means is the notes
  /// domain's, and sync never learns it.
  @override
  Future<List<String>> purgeable() => _notes.trashedPastRetention();

  @override
  Future<void> forget(String recordId) => _notes.forget(recordId);

  @override
  Map<String, Object?> payloadToJson(NoteSnapshot payload) => payload.toJson();

  @override
  NoteSnapshot jsonToPayload(Map<String, Object?> json) =>
      NoteSnapshot.fromJson(json);
}
