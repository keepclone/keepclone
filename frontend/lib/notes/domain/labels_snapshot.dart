import 'dart:convert';

import '../../sync/domain/record_kind.dart';
import '../../sync/domain/record_payload.dart';
import 'label_entry.dart';

/// The account's whole label set, as one record.
///
/// One record rather than one per label: a label set is tiny (20 labels is
/// about a kilobyte), so rewriting it on a rename is free, and one record
/// means there is nothing to enumerate -- a device that knows the id knows
/// the set (`doc/adr/0018-records-on-the-wire.md`).
///
/// Its id is random per account and lives only inside the encrypted settings
/// record, because the size of *this* payload is what would reveal how many
/// labels the account has.
class LabelsSnapshot {
  const LabelsSnapshot(this.entries);

  /// Every entry the writing device knew about, keyed by id -- including the
  /// trashed, merged and purged ones. Dropping those would let the merge
  /// resurrect them from a device holding an older copy.
  final Map<String, LabelEntry> entries;

  Map<String, Object?> toJson() => {
    'kind': RecordKind.labels.wireName,
    'entries': {
      for (final entry in entries.values) entry.id: _entryToJson(entry),
    },
  };

  String encode() => jsonEncode(toJson());

  static LabelsSnapshot fromJson(Map<String, Object?> json) {
    final raw = json['entries'];
    if (raw is! Map) {
      throw FormatException('expected a labels entry map, got $raw');
    }
    final entries = <String, LabelEntry>{};
    for (final id in raw.keys) {
      final value = raw[id];
      if (value is! Map) {
        throw FormatException('expected a labels entry, got $value');
      }
      entries['$id'] = _entryFromJson('$id', value.cast<String, Object?>());
    }
    return LabelsSnapshot(entries);
  }
}

Map<String, Object?> _entryToJson(LabelEntry entry) => {
  'state': entry.state.wireName,
  'updated_at': entry.updatedAt.toUtc().toIso8601String(),
  ...switch (entry) {
    ActiveLabel(:final name) => {'name': name},
    TrashedLabel(:final name) => {'name': name},
    MergedLabel(:final into) => {'into': into},
    PurgedLabel() => const <String, Object?>{},
  },
};

LabelEntry _entryFromJson(String id, Map<String, Object?> json) {
  final updatedAt = parseRecordTime(json['updated_at']);
  return switch (LabelState.fromWire(json['state'])) {
    LabelState.active => ActiveLabel(
      id: id,
      updatedAt: updatedAt,
      name: _requireString(json['name'], 'name'),
    ),
    LabelState.trashed => TrashedLabel(
      id: id,
      updatedAt: updatedAt,
      name: _requireString(json['name'], 'name'),
    ),
    LabelState.merged => MergedLabel(
      id: id,
      updatedAt: updatedAt,
      into: _requireString(json['into'], 'into'),
    ),
    LabelState.purged => PurgedLabel(id: id, updatedAt: updatedAt),
  };
}

String _requireString(Object? value, String field) {
  if (value is! String) {
    throw FormatException('label entry needs a string "$field", got $value');
  }
  return value;
}
