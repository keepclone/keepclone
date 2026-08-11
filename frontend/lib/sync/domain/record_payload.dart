import 'dart:convert';

import 'record_kind.dart';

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

  /// Reads the envelope's contents far enough to route them.
  ///
  /// Throws [FormatException] when the payload is not an object or names a
  /// kind this build does not know, so the caller skips one record rather
  /// than applying it as the wrong thing.
  static RecordPayload decode(String payload) {
    final Object? decoded = jsonDecode(payload);
    if (decoded is! Map<String, Object?>) {
      throw FormatException('expected a record object, got $decoded');
    }
    return RecordPayload(
      kind: RecordKind.fromWire(decoded['kind']),
      json: decoded,
    );
  }
}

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
