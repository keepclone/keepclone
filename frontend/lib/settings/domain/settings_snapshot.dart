import '../../sync/domain/record_kind.dart';
import '../../sync/domain/record_payload.dart';

/// The account's settings, as one record.
///
/// It holds the pointers a fresh device needs: where the labels record lives,
/// and where device names live. That is the point of it -- the settings
/// record's own id is derivable, so it is the one thing a fresh device can
/// find, and everything else is reached from inside it
/// (`doc/adr/0018-records-on-the-wire.md`).
///
/// It is deliberately **not** written at account creation. A record that
/// exists from the first moment of an account is the lowest surviving
/// sequence and therefore easy to point at; see the settings-identification
/// residual in `doc/security.md`.
class SettingsSnapshot {
  const SettingsSnapshot({
    this.labelsRecordId,
    this.devicesRecordId,
    this.recoveryKitSaved = false,
    this.trashWindowDays,
    this.snapshotCadenceSeconds,
  });

  /// Null on an account that has never created a label.
  final String? labelsRecordId;

  /// Null on an account that has never named a device.
  final String? devicesRecordId;

  /// Whether the recovery kit prompt has been answered, on any device.
  ///
  /// Defaults to false when absent, so a snapshot written by a build that
  /// predates the prompt reads as "not yet answered" rather than as an error.
  final bool recoveryKitSaved;

  /// How long a trashed note is kept, or null on an account that has never
  /// said.
  ///
  /// Absent rather than seven when unset, for the reason the pointers are
  /// absent: a device applying this snapshot keeps its own value for a field
  /// the snapshot does not carry, so a build that predates the setting
  /// cannot reset the account's.
  final int? trashWindowDays;

  /// How long a record stays quiet before its snapshot is taken, or null
  /// when unset. Absent for the same reason.
  final int? snapshotCadenceSeconds;

  Map<String, Object?> toJson() => {
    'kind': RecordKind.settings.wireName,
    if (labelsRecordId != null) 'labels_record_id': labelsRecordId,
    if (devicesRecordId != null) 'devices_record_id': devicesRecordId,
    'recovery_kit_saved': recoveryKitSaved,
    if (trashWindowDays != null) 'trash_window_days': trashWindowDays,
    if (snapshotCadenceSeconds != null)
      'snapshot_cadence_seconds': snapshotCadenceSeconds,
  };

  String encode() => encodeRecordPayload(toJson());

  static SettingsSnapshot fromJson(Map<String, Object?> json) {
    return SettingsSnapshot(
      labelsRecordId: _optionalString(json['labels_record_id'], 'labels'),
      devicesRecordId: _optionalString(json['devices_record_id'], 'devices'),
      recoveryKitSaved: json['recovery_kit_saved'] == true,
      trashWindowDays: _optionalInt(json['trash_window_days'], 'trash_window'),
      snapshotCadenceSeconds: _optionalInt(
        json['snapshot_cadence_seconds'],
        'snapshot_cadence',
      ),
    );
  }
}

/// A pointer that is absent until the thing it points at exists.
String? _optionalString(Object? value, String what) {
  if (value == null || value is String) return value as String?;
  throw FormatException('settings "${what}_record_id" must be a string');
}

/// A setting that is absent until somebody changes it.
///
/// A wrong type is a `FormatException` rather than a silent default: the
/// record is held and says so, where substituting the default would leave
/// the user's own choice quietly discarded
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
int? _optionalInt(Object? value, String what) {
  if (value == null || value is int) return value as int?;
  throw FormatException('settings "$what" must be a whole number');
}
