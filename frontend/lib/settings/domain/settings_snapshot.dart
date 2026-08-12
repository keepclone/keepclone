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

  Map<String, Object?> toJson() => {
    'kind': RecordKind.settings.wireName,
    if (labelsRecordId != null) 'labels_record_id': labelsRecordId,
    if (devicesRecordId != null) 'devices_record_id': devicesRecordId,
    'recovery_kit_saved': recoveryKitSaved,
  };

  String encode() => encodeRecordPayload(toJson());

  static SettingsSnapshot fromJson(Map<String, Object?> json) {
    return SettingsSnapshot(
      labelsRecordId: _optionalString(json['labels_record_id'], 'labels'),
      devicesRecordId: _optionalString(json['devices_record_id'], 'devices'),
      recoveryKitSaved: json['recovery_kit_saved'] == true,
    );
  }
}

/// A pointer that is absent until the thing it points at exists.
String? _optionalString(Object? value, String what) {
  if (value == null || value is String) return value as String?;
  throw FormatException('settings "${what}_record_id" must be a string');
}
