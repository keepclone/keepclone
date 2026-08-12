import '../../sync/domain/record_kind.dart';
import '../../sync/domain/record_payload.dart';

/// One device's name, as it travels.
class DeviceNameEntry {
  const DeviceNameEntry({
    required this.deviceId,
    required this.name,
    required this.updatedAt,
    this.payloadGeneration,
  });

  final String deviceId;
  final String name;
  final DateTime updatedAt;

  /// The payload generation that device writes, or null when its entry was
  /// written by a build that predates the field
  /// (`doc/adr/0026-payload-format-versioning.md` §6).
  ///
  /// **A warning channel, not an enforcement one.** Siblings read it to say
  /// "another device writes generation N; update this one" before the first
  /// record has to be held. It is best-effort by construction: this device
  /// re-assembles the record from what it stored, so a generation it never
  /// stored is one it cannot report.
  final int? payloadGeneration;

  /// The same entry, announcing [generation] as what its device writes.
  DeviceNameEntry announcing(int generation) => DeviceNameEntry(
    deviceId: deviceId,
    name: name,
    updatedAt: updatedAt,
    payloadGeneration: generation,
  );
}

/// Every device name the account knows, as one record.
///
/// It takes the labels record's shape because it has the labels record's
/// problem: two devices renaming while both offline must not clobber each
/// other, so this is a map merged per entry rather than a payload replaced
/// wholesale (`doc/adr/0018-records-on-the-wire.md`).
///
/// Unlike labels there is no trashed or purged state. An entry for a device
/// that has been revoked is harmless -- the devices list is driven by what the
/// server returns, so a name nothing matches is simply never shown.
class DevicesSnapshot {
  const DevicesSnapshot(this.entries);

  /// Keyed by device id.
  final Map<String, DeviceNameEntry> entries;

  Map<String, Object?> toJson() => {
    'kind': RecordKind.devices.wireName,
    'entries': {
      for (final entry in entries.values)
        entry.deviceId: {
          'name': entry.name,
          'updated_at': entry.updatedAt.toUtc().toIso8601String(),
          if (entry.payloadGeneration != null)
            'payload_generation': entry.payloadGeneration,
        },
    },
  };

  String encode() => encodeRecordPayload(toJson());

  static DevicesSnapshot fromJson(Map<String, Object?> json) {
    final raw = json['entries'];
    if (raw is! Map) {
      throw FormatException('expected a devices entry map, got $raw');
    }
    final entries = <String, DeviceNameEntry>{};
    for (final deviceId in raw.keys) {
      final value = raw[deviceId];
      if (value is! Map) {
        throw FormatException('expected a devices entry, got $value');
      }
      final fields = value.cast<String, Object?>();
      entries['$deviceId'] = DeviceNameEntry(
        deviceId: '$deviceId',
        name: _requireString(fields['name'], 'name'),
        updatedAt: parseRecordTime(fields['updated_at']),
        payloadGeneration: _optionalGeneration(fields['payload_generation']),
      );
    }
    return DevicesSnapshot(entries);
  }

  /// Union by device id, newest entry winning per id.
  ///
  /// The same function on every device, so two that have seen the same set of
  /// writes agree without talking to each other.
  static Map<String, DeviceNameEntry> merge(
    Map<String, DeviceNameEntry> ours,
    Map<String, DeviceNameEntry> theirs,
  ) {
    final merged = Map<String, DeviceNameEntry>.from(ours);
    for (final entry in theirs.values) {
      final existing = merged[entry.deviceId];
      if (existing == null || entry.updatedAt.isAfter(existing.updatedAt)) {
        merged[entry.deviceId] = entry;
      }
    }
    return merged;
  }
}

String _requireString(Object? value, String field) {
  if (value is! String) {
    throw FormatException('devices entry needs a string "$field", got $value');
  }
  return value;
}

/// A generation an entry may legitimately not carry.
///
/// Absent means the writing build predated the field, which is a fact about
/// that device rather than a broken record. Present and not a generation is
/// a broken record, and says so.
int? _optionalGeneration(Object? value) {
  if (value == null) return null;
  if (value is! int || value < 1) {
    throw const FormatException(
      'devices entry generation must be a generation',
    );
  }
  return value;
}
