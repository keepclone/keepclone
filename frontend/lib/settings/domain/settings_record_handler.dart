import '../../sync/domain/fork_outcome.dart';
import '../../sync/domain/record_fetch.dart';
import '../../sync/domain/record_handler.dart';
import '../../sync/domain/record_ids.dart';
import '../../sync/domain/record_kind.dart';
import '../../sync/domain/sync_severity.dart';
import 'settings_snapshot.dart';

/// How the account's settings record crosses the wire
/// (`doc/adr/0023-records-route-to-their-domain.md`).
///
/// The one record whose address is derived rather than stored, which is what
/// makes it the entry point a fresh device can find on its own
/// (`doc/adr/0018-records-on-the-wire.md`).
///
/// It is also the record that carries where the *other* records live — and
/// nothing about that is written here. Being the entry point is declared
/// once, in [fetchedWhen], and the gateway draws the consequence: when this
/// record lands it compares the addresses either side of the apply and tells
/// whichever handler owns one that moved. Naming labels and devices here
/// would be one feature knowing two others by name, and would go stale the
/// day a third pointer appeared.
class SettingsRecordHandler extends RecordHandler<SettingsSnapshot> {
  SettingsRecordHandler({required RecordIds Function() recordIds})
    : _recordIds = recordIds;

  /// Resolved per call rather than held, because the ids come from the
  /// account's keys — which this handler outlives: it is built at startup,
  /// and the keys arrive when someone signs in.
  final RecordIds Function() _recordIds;

  @override
  RecordKind get kind => RecordKind.settings;

  /// One shape so far, and its decoder reads that first generation.
  @override
  int get supportedGeneration => 1;

  @override
  Set<String> get payloadFields => const {
    'labels_record_id',
    'devices_record_id',
    'recovery_kit_saved',
    'trash_window_days',
    'snapshot_cadence_seconds',
  };

  /// This is the record the other addresses live inside, so a hold on it
  /// stops the account's own pointers moving: a label set or a devices
  /// record the account relocates is not found, and this device keeps
  /// writing to where they used to be
  /// (`doc/adr/0018-records-on-the-wire.md`).
  @override
  SyncSeverity get holdSeverity => SyncSeverity.systemic;

  @override
  bool get keepsOnlyNewestVersion => true;

  /// The account's entry point, and the only kind that may be: its address
  /// is derived from the keys rather than stored, and every other address is
  /// inside its payload.
  @override
  RecordFetch get fetchedWhen => RecordFetch.accountEntryPoint;

  /// Derived from the account's keys rather than stored anywhere, which is
  /// what makes it findable by a device that has only just enrolled.
  @override
  Future<String> addressOf(String? subject) async => _recordIds().settings;

  @override
  Future<String?> knownAddress() async => _recordIds().settings;

  /// A stale settings version goes out as it stands.
  ///
  /// The pointers are write-once and `recovery_kit_saved` merges by OR, so a
  /// version assembled before the account moved on says the same thing the
  /// newer one does. The two durations are last-write-wins and genuinely can
  /// lose one side of a race — and still proceed, because what a lost race
  /// costs is one re-selection of a duration rather than anything the user
  /// wrote, and nothing else in this record is derived from either field
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §3).
  @override
  Future<ForkOutcome> resolveFork(String recordId, Map<String, Object?> json) =>
      Future.value(ForkOutcome.pushAnyway);

  /// Never: one record for the whole account, which the account keeps for as
  /// long as it exists. There is no trash for it to fall out of.
  @override
  Future<List<String>> purgeable() async => const [];

  /// Nothing, for the same reason -- no tombstone for this kind can arrive.
  @override
  Future<void> forget(String recordId) async {}

  @override
  Map<String, Object?> payloadToJson(SettingsSnapshot payload) =>
      payload.toJson();

  @override
  SettingsSnapshot jsonToPayload(Map<String, Object?> json) =>
      SettingsSnapshot.fromJson(json);
}
