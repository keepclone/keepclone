import 'package:keepclone/sync/domain/record_handler.dart';

import '../../settings/domain/settings_service.dart';
import '../../sync/domain/fork_outcome.dart';
import '../../sync/domain/record_fetch.dart';
import '../../sync/domain/record_kind.dart';
import '../../sync/domain/sync_severity.dart';
import 'devices_snapshot.dart';

/// How the account's device names cross the wire
/// (`doc/adr/0023-records-route-to-their-domain.md`).
///
/// It takes the labels handler's shape because the record has the labels
/// record's problem: one record for the whole account, found through the
/// settings pointers, and merged by union rather than overwritten.
class DevicesRecordHandler extends RecordHandler<DevicesSnapshot> {
  DevicesRecordHandler({required SettingsService settings})
    : _settings = settings;

  final SettingsService _settings;

  @override
  RecordKind get kind => RecordKind.devices;

  /// One shape so far, and its decoder reads that first generation.
  @override
  int get supportedGeneration => 1;

  /// The whole set is one field, as it is for labels: a device's entry is
  /// inside `entries`, and what an entry carries is the snapshot's to say.
  @override
  Set<String> get payloadFields => const {'entries'};

  /// A held devices record can block enrolling another device: this is the
  /// set an enrolment adds itself to, and one that will not travel leaves
  /// the new device unnamed on the account
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6).
  @override
  SyncSeverity get holdSeverity => SyncSeverity.systemic;

  @override
  bool get keepsOnlyNewestVersion => true;

  /// One record for the whole account, addressed from inside the settings
  /// record, and small: the account screen shows names, and reaching them by
  /// scanning the log would mean showing device ids until it got there.
  @override
  RecordFetch get fetchedWhen => RecordFetch.afterEntryPoint;

  @override
  Future<String> addressOf(String? subject) => _settings.devicesRecordId();

  @override
  Future<String?> knownAddress() => _settings.knownDevicesRecordId();

  /// Rebuilt rather than pushed, for the labels record's reason: the names
  /// merge by union on arrival, so a payload assembled now already holds
  /// both sides.
  @override
  Future<ForkOutcome> resolveFork(
    String recordId,
    Map<String, Object?> json,
  ) async {
    await markDirty();
    return ForkOutcome.resolved;
  }

  /// Never: one record for the whole account, which the account keeps for as
  /// long as it exists. There is no trash for it to fall out of.
  @override
  Future<List<String>> purgeable() async => const [];

  /// Nothing, for the same reason -- no tombstone for this kind can arrive.
  @override
  Future<void> forget(String recordId) async {}

  @override
  Map<String, Object?> payloadToJson(DevicesSnapshot payload) =>
      payload.toJson();

  @override
  DevicesSnapshot jsonToPayload(Map<String, Object?> json) =>
      DevicesSnapshot.fromJson(json);

  /// Adopts the record's id when this device does not have one yet -- the
  /// same reason the labels record adopts.
  @override
  Future<void> applyRecord(String recordId, Map<String, Object?> json) async {
    if (await _settings.knownDevicesRecordId() == null) {
      await _settings.adoptDevicesRecordId(recordId);
    }
    await super.applyRecord(recordId, json);
  }

  /// Republishes every name this device knows to wherever the account moved
  /// them.
  ///
  /// The same recovery the label set has, and for the same reason: names
  /// merge by union, so a device that lost the settings race would otherwise
  /// leave its own under an id nobody reads. Device names never had it.
  @override
  Future<void> onAddressMoved() => markDirty();
}
