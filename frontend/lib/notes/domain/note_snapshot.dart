import '../../sync/domain/record_kind.dart';
import '../../sync/domain/record_payload.dart';
import 'fork_origin.dart';
import 'note_attachment.dart';
import 'note_copy_cause.dart';

/// A whole note as it crosses the network: metadata and document content in
/// one payload.
///
/// The Note/Document split is real inside this client -- the list reads note
/// state without touching document blobs, and `EditorSession` owns the
/// document -- but it stops at the wire. The server stores one snapshot per
/// note version and never opens it, so there is nothing there for a second
/// stream to be useful to. See `doc/adr/0011-one-snapshot-per-note.md`.
///
/// Every field here is encrypted together with the rest once a real
/// [SyncCodec] is in place, which is why client timestamps live inside the
/// payload rather than beside it.
class NoteSnapshot {
  const NoteSnapshot({
    required this.title,
    required this.pinned,
    required this.archived,
    required this.labelIds,
    required this.createdAt,
    required this.updatedAt,
    required this.document,
    required this.rank,
    this.attachments = const [],
    this.colour,
    this.trashedAt,
    this.forkedFrom,
    this.copyCause,
  });

  final String title;
  final bool pinned;
  final bool archived;

  /// Label **ids**, exactly as the note carries them.
  ///
  /// An id may be an alias for another entry, so a reader resolves them
  /// through `LabelIndex` rather than comparing them raw. They are not
  /// normalised on the way out, per ADR-0018: doing so would show label
  /// edits nobody made in a history diff.
  final List<String> labelIds;

  final DateTime createdAt;
  final DateTime updatedAt;

  /// AppFlowy's `Document.toJson()`, or null for a note never opened.
  final Map<String, Object?>? document;

  /// The note's colour as `#RRGGBB`, or null for Default.
  ///
  /// **The stored value is always the light one**, whatever brightness the
  /// palette was open in: it is the colour's identity, not its rendering,
  /// and each device paints its own brightness from it
  /// (`doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md`).
  ///
  /// Carried verbatim in both directions. A value this build cannot read
  /// renders uncoloured and is re-emitted exactly as it arrived, so a device
  /// that does understand it keeps it -- colour is decoration, and holding
  /// the record over one would cost the user their text.
  final String? colour;

  /// The note's place in the user's own order
  /// (`core/util/rank_between.dart`).
  ///
  /// **Required, in both directions.** Every note has one from the moment it
  /// is created, so a payload without one is not an older note, it is a
  /// malformed record -- and [fromJson] refuses it rather than filling one
  /// in. A substituted rank would be a position nobody chose, pushed back to
  /// the account as though somebody had.
  ///
  /// Two notes may legitimately share one: minting is deterministic, so two
  /// devices that were offline when they made their first note compute the
  /// same string. The list breaks that tie by id, which is what makes the
  /// order identical everywhere (`notes/data/note_repository.dart`).
  final String rank;

  /// The blobs the note holds, in the order it holds them.
  ///
  /// A list of references, never bytes: the blobs live under their own
  /// addresses and are fetched lazily
  /// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`). The
  /// order is the user's, which is why it is a list rather than a set --
  /// it is what a grid draws in.
  ///
  /// **An absent key is a note with none.** The field grew inside payload
  /// generation 1: nothing had shipped when it landed, so a payload without
  /// it is an ordinary note rather than an older one, and a reader that does
  /// not know the field carries it through an edit byte for byte
  /// (`RecordHandler.payloadFields`, `doc/adr/0026-payload-format-versioning.md`).
  ///
  /// A note holding one of these and nothing else is not empty: a photograph
  /// is content.
  final List<NoteAttachment> attachments;

  /// When the note went to the trash, or null while it is live.
  ///
  /// Deletion converges through this stamp, not through the server: siblings
  /// learn a note is trashed by ordinary sync and run their own retention
  /// timer from the moment it was trashed rather than from whenever they
  /// heard about it. The server-side purge that follows is only garbage
  /// collection.
  ///
  /// **A payload without it is a live note.** That is the whole reading:
  /// absence is how a live note is expressed, and nothing else is inferred
  /// from it. Recognising a payload too old to carry a field is the
  /// envelope's job, not this field's
  /// (`doc/adr/0026-payload-format-versioning.md`).
  final DateTime? trashedAt;

  /// The note this one forked off, for a conflict copy, and null for every
  /// other note.
  ///
  /// It travels in the payload so the copy is recognisable as one on every
  /// device, not only on the one that resolved the fork
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  final ForkOrigin? forkedFrom;

  /// Why this note was kept as a copy, and null for every note that is not
  /// one — which is nearly all of them.
  ///
  /// **Provenance and marking are two fields, not one.** [forkedFrom] says
  /// where the copy came from and is permanent; this says the copy is still
  /// waiting to be reviewed, and "keep both" clears it while leaving the
  /// origin exactly where it is. Collapsing them would make resolving a
  /// conflict destroy the lineage a history view walks.
  ///
  /// It travels in the payload because the review works on any device: the
  /// device that made the copy is often not the one the user is holding
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  final NoteCopyCause? copyCause;

  Map<String, Object?> toJson() {
    final trashedStamp = trashedAt?.toUtc().toIso8601String();
    return {
      'kind': RecordKind.note.wireName,
      'title': title,
      'pinned': pinned,
      'archived': archived,
      'label_ids': labelIds,
      'created_at': createdAt.toUtc().toIso8601String(),
      'updated_at': updatedAt.toUtc().toIso8601String(),
      if (colour != null) 'colour': colour,
      'rank': rank,
      if (trashedStamp != null) 'trashed_at': trashedStamp,
      if (forkedFrom != null) 'forked_from': forkedFrom?.toJson(),
      if (copyCause != null) 'copy_cause': copyCause?.wireName,
      if (attachments.isNotEmpty)
        'attachments': [for (final each in attachments) each.toJson()],
      if (document != null) 'document': document,
    };
  }

  String encode() => encodeRecordPayload(toJson());

  /// Reads a note payload written by [encode], on this or another device.
  ///
  /// Throws [FormatException] when the payload is not a note snapshot this
  /// build understands, so a caller can skip one bad note rather than
  /// corrupt it.
  static NoteSnapshot fromJson(Map<String, Object?> json) {
    return NoteSnapshot(
      title: json['title'] as String? ?? '',
      pinned: json['pinned'] as bool? ?? false,
      archived: json['archived'] as bool? ?? false,
      labelIds:
          (json['label_ids'] as List?)?.cast<String>() ?? const <String>[],
      createdAt: parseRecordTime(json['created_at']),
      updatedAt: parseRecordTime(json['updated_at']),
      // Read as a string or not at all. A cast would throw on a writer that
      // sent a number, and a note whose payload throws is a note quarantined
      // over its decoration.
      colour: json['colour'] is String ? json['colour'] as String : null,
      rank: _requiredRank(json['rank']),
      attachments: NoteAttachment.listFromJson(json['attachments']),
      trashedAt: parseOptionalRecordTime(json['trashed_at']),
      forkedFrom: ForkOrigin.fromJson(json['forked_from']),
      copyCause: NoteCopyCause.fromWire(json['copy_cause']),
      document: (json['document'] as Map?)?.cast<String, Object?>(),
    );
  }

  /// The rank a note payload has to carry, or a refusal.
  ///
  /// Unlike [colour], there is nothing sensible to fall back to: every
  /// reader below this orders by the field, and a note handed a rank it was
  /// never given lands somewhere nobody put it -- on this device and, once
  /// re-pushed, on every other. Holding the one record instead is what
  /// ADR-0024 is for.
  static String _requiredRank(Object? value) {
    if (value is! String) {
      throw FormatException('expected a rank, got $value');
    }
    return value;
  }
}
