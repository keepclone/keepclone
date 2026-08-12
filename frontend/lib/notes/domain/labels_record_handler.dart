import 'package:keepclone/sync/domain/record_handler.dart';

import '../../settings/domain/settings_service.dart';
import '../../sync/domain/fork_outcome.dart';
import '../../sync/domain/record_fetch.dart';
import '../../sync/domain/record_kind.dart';
import '../../sync/domain/sync_severity.dart';
import 'labels_snapshot.dart';

/// How the account's label set crosses the wire
/// (`doc/adr/0023-records-route-to-their-domain.md`).
///
/// The one class in the notes feature that knows a record exists, and
/// therefore the one that reads the settings pointers. Addressing is why it
/// holds [SettingsService]: the label set is found through the pointer map,
/// which is the account's enrolment entry point rather than a routing table
/// (`doc/adr/0018-records-on-the-wire.md`). No label rule crosses that way.
class LabelsRecordHandler extends RecordHandler<LabelsSnapshot> {
  LabelsRecordHandler({required SettingsService settings})
    : _settings = settings;

  final SettingsService _settings;

  @override
  RecordKind get kind => RecordKind.labels;

  /// One shape so far, and its decoder reads that first generation.
  @override
  int get supportedGeneration => 1;

  /// The whole set is one field. What an entry holds is inside `entries`,
  /// where a newer writer's addition rides along untouched rather than
  /// needing a name here.
  @override
  Set<String> get payloadFields => const {'entries'};

  /// A held label set costs the account stale chips on notes that otherwise
  /// keep working: a label added elsewhere does not show up, and one renamed
  /// here does not travel. Nothing stops.
  @override
  SyncSeverity get holdSeverity => SyncSeverity.local;

  @override
  bool get keepsOnlyNewestVersion => true;

  /// The shell shows label names, so a device that has to wait for the
  /// cursor scan to reach the label set renders notes carrying labels it
  /// cannot resolve. Its address is inside the settings record.
  @override
  RecordFetch get fetchedWhen => RecordFetch.afterEntryPoint;

  @override
  Future<String> addressOf(String? subject) => _settings.labelsRecordId();

  @override
  Future<String?> knownAddress() => _settings.knownLabelsRecordId();

  /// A stale label set is rebuilt rather than pushed.
  ///
  /// Applying this record already merged the account's entries into the
  /// local set, so a payload assembled now carries both sides — the
  /// re-assembly *is* the resolution, and the frozen row is superseded by it
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). Nothing is lost that
  /// the union did not already hold.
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
  Map<String, Object?> payloadToJson(LabelsSnapshot payload) =>
      payload.toJson();

  @override
  LabelsSnapshot jsonToPayload(Map<String, Object?> json) =>
      LabelsSnapshot.fromJson(json);

  /// Adopts the record's id when this device does not have one yet.
  ///
  /// Without the adoption a device that sees the label set before the
  /// settings record explaining it would mint a second id for a set that
  /// already has one, and the account would end up carrying two labels
  /// records with no way to tell which is current.
  @override
  Future<void> applyRecord(String recordId, Map<String, Object?> json) async {
    if (await _settings.knownLabelsRecordId() == null) {
      await _settings.adoptLabelsRecordId(recordId);
    }
    await super.applyRecord(recordId, json);
  }

  /// Republishes the whole local set to wherever the account moved it.
  ///
  /// The device that lost the settings race is still holding every label it
  /// created under an id nobody reads, and the set merges by union, so
  /// pushing it to the new id is what puts the two halves back together
  /// (`doc/adr/0018-records-on-the-wire.md`). It fires once per divergence:
  /// by the time this runs the ids agree, so the next settings record says
  /// nothing new.
  @override
  Future<void> onAddressMoved() => markDirty();
}
