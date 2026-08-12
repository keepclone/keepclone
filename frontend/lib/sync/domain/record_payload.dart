import 'dart:convert';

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
  const RecordPayload({required this.kind, required this.json});

  final RecordKind kind;
  final Map<String, Object?> json;

  /// The version this payload's edit started from, or null for a record's
  /// first version.
  String? get parentChangeId => parentChangeIdIn(json);

  /// Reads the envelope's contents far enough to route them.
  ///
  /// Throws [UnreadableRecord] when the payload is not a record object or
  /// names a kind this build does not know, so the caller holds one record
  /// rather than applying it as the wrong thing
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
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
    return RecordPayload(
      kind: RecordKind.fromWire(decoded['kind']),
      json: decoded,
    );
  }
}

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
