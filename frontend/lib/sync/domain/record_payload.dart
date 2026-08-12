import 'dart:convert';

import 'payload_format.dart';
import 'record_kind.dart';
import 'unreadable_record.dart';

/// A decoded record payload, before anything knows what it holds.
///
/// The server stores an opaque blob and cannot say what kind of thing it is,
/// so the client reads the kind out of the payload itself and dispatches on
/// it (`doc/adr/0018-records-on-the-wire.md`). Splitting that from the
/// per-kind decoding keeps the dispatch in one place and stops each record
/// type re-parsing the same JSON.
class RecordPayload {
  const RecordPayload({
    required this.kind,
    required this.format,
    required this.json,
  });

  final RecordKind kind;

  /// What the writer declared about the generation it wrote in, and which
  /// older readers it is safe for
  /// (`doc/adr/0026-payload-format-versioning.md`).
  final PayloadFormat format;

  final Map<String, Object?> json;

  /// The version this payload's edit started from, or null for a record's
  /// first version.
  String? get parentChangeId => parentChangeIdIn(json);

  /// Reads the envelope's contents far enough to route them.
  ///
  /// Throws [UnreadableRecord] when the payload is not a record object,
  /// names a kind this build does not know, or does not declare its format,
  /// so the caller holds one record rather than applying it as the wrong
  /// thing or guessing which generation wrote it
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`,
  /// `doc/adr/0026-payload-format-versioning.md`).
  ///
  /// **The kind is read before the format, and the order is deliberate.**
  /// Both failures hold the record, so the tie-breaker is what a held
  /// version can be reported as: the ledger re-decodes a held payload to
  /// name its kind, and reading the format first would leave every
  /// malformed-envelope hold unable to say which record type it was.
  ///
  /// What went wrong is reported as a constant and never as the offending
  /// value: this is the outermost read of a payload that is somebody's
  /// private notes.
  static RecordPayload decode(String payload) {
    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      throw const UnreadableRecord(malformedPayload);
    }
    if (decoded is! Map<String, Object?>) {
      throw const UnreadableRecord(malformedPayload);
    }
    final kind = RecordKind.fromWire(decoded['kind']);
    return RecordPayload(
      kind: kind,
      format: PayloadFormat.fromJson(decoded),
      json: decoded,
    );
  }
}

/// [content] with this build's format stamp on it, ready to cross the wire.
///
/// **The one place a payload is stamped.** Every record leaving this device
/// carries the triple, from the first release, so that a reader never has to
/// treat an absent field as a generation of its own
/// (`doc/adr/0026-payload-format-versioning.md`). The stamp is written last
/// and therefore wins: a payload cannot carry a format of its own into an
/// assembly, whether it came from a domain or was round-tripped from a
/// newer writer.
Map<String, Object?> stampRecordPayload(Map<String, Object?> content) => {
  ...content,
  ...PayloadFormat.current.toJson(),
};

/// [content] stamped and encoded, as one whole record payload.
String encodeRecordPayload(Map<String, Object?> content) =>
    jsonEncode(stampRecordPayload(content));

/// Where a payload names the version its edit started from.
///
/// In the envelope beside the kind rather than inside each kind's own
/// fields: causality is a property of the record crossing the wire, not of
/// what the record happens to hold, and one place to write it is one place
/// to read it (`doc/adr/0027-fork-detection-and-resolution.md`).
const parentChangeIdKey = 'parent_change_id';

/// The change id a payload names as its parent, or null when it is a root.
///
/// **Absence is a fact, not a gap.** A record's first version has no parent
/// and cannot conflict, so nothing reads a missing field as "unknown".
String? parentChangeIdIn(Map<String, Object?> json) =>
    json[parentChangeIdKey] as String?;

/// Reads an ISO-8601 timestamp from a payload, in local time.
///
/// Shared by every record kind: the times the UI needs travel inside the
/// payload, because the log itself carries none
/// (`doc/adr/0012-blind-append-only-log.md`).
DateTime parseRecordTime(Object? value) {
  if (value is! String) {
    throw FormatException('expected an ISO-8601 timestamp, got $value');
  }
  return DateTime.parse(value).toLocal();
}

/// Reads a timestamp a payload may legitimately omit.
///
/// Absent means the writer had nothing to say -- a note that is not in the
/// trash carries no trash stamp -- so it reads as null. A value that is
/// present but not a timestamp still throws: an omission is a fact, a
/// malformed field is a broken record.
DateTime? parseOptionalRecordTime(Object? value) =>
    value == null ? null : parseRecordTime(value);
