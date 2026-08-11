import 'dart:convert';

import '../../sync/domain/record_kind.dart';
import '../../sync/domain/record_payload.dart';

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
    this.rank,
    this.trashed = false,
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

  /// Lexicographic manual-order key; null until the note is first reordered.
  final String? rank;

  /// Whether the note sits in the trash.
  ///
  /// Deletion converges through this flag, not through the server: siblings
  /// learn a note is trashed by ordinary sync and run their own retention
  /// timer. The server-side purge that follows is only garbage collection.
  final bool trashed;

  Map<String, Object?> toJson() => {
    'kind': RecordKind.note.wireName,
    'title': title,
    'pinned': pinned,
    'archived': archived,
    'label_ids': labelIds,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    if (rank != null) 'rank': rank,
    if (trashed) 'trashed': true,
    if (document != null) 'document': document,
  };

  String encode() => jsonEncode(toJson());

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
      rank: json['rank'] as String?,
      trashed: json['trashed'] as bool? ?? false,
      document: (json['document'] as Map?)?.cast<String, Object?>(),
    );
  }
}
