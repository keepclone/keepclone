import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../core/transactor.dart';
import '../../sync/domain/record_gateway.dart';
import '../../sync/domain/record_kind.dart';
import '../data/settings_repository.dart';
import 'client_settings.dart';
import 'settings_snapshot.dart';

/// What the account knows about itself: where its other records live, and
/// whether anyone has answered the recovery-kit prompt.
///
/// The settings record's own id is derived rather than stored, so it is the
/// only record a fresh device can find without being told; everything
/// reachable from it -- the label set and the account's device names -- is
/// found by fetching it first. Deriving it is `SettingsRecordHandler`'s, like
/// every other address (`doc/adr/0023-records-route-to-their-domain.md`);
/// what this service owns is the pointers, which are rows.
///
/// Each pointer is minted on first use rather than at account creation. A
/// settings record that exists from the account's first moment is its lowest
/// surviving sequence, and therefore the easiest record on the server to point
/// at (`doc/security.md`). The same holds for the two settings the user can
/// change: reading one returns a default over a missing row and writes
/// nothing, so an account that has never opened the settings screen still has
/// no settings record.
class SettingsService {
  SettingsService({
    required SettingsRepository repository,
    required RecordGateway gateway,
    required Transactor transactor,
    Uuid? uuid,
  }) : _repository = repository,
       _gateway = gateway,
       _transactor = transactor,
       _uuid = uuid ?? const Uuid() {
    _subscription = watch().listen((settings) => _current = settings);
  }

  final SettingsRepository _repository;
  final RecordGateway _gateway;
  final Transactor _transactor;

  final Uuid _uuid;

  /// The row as values, kept current so a caller that needs one *now* --
  /// a timer being armed, a cutoff being computed -- has a duration rather
  /// than a future.
  ///
  /// Seeded with the defaults, because the first read of the row is
  /// asynchronous and a consumer asking in between must still get a usable
  /// answer. Followed rather than refreshed on write: signing out clears the
  /// row without passing through this service, and the stream says so.
  ClientSettings _current = const ClientSettings();

  late final StreamSubscription<ClientSettings> _subscription;

  /// The settings this device is acting on, right now.
  ClientSettings get current => _current;

  /// The settings this device is acting on, and every later state of them.
  ///
  /// What the settings screen renders, so a value another device changed
  /// appears here without anything asking for it.
  Stream<ClientSettings> watch() =>
      _repository.watchSnapshot().map(ClientSettings.fromSnapshot);

  /// Stops following the row. Called by `SettingsModule`, which built this.
  void dispose() => unawaited(_subscription.cancel());

  /// Where the label set syncs, minting an id if this is the first label.
  Future<String> labelsRecordId() async => _mintIfAbsent(
    (current) => current?.labelsRecordId,
    (id, current) => _repository.store(
      labelsRecordId: id,
      devicesRecordId: current?.devicesRecordId,
    ),
  );

  /// Where device names sync, minting an id if this is the first rename.
  Future<String> devicesRecordId() async => _mintIfAbsent(
    (current) => current?.devicesRecordId,
    (id, current) => _repository.store(
      labelsRecordId: current?.labelsRecordId,
      devicesRecordId: id,
    ),
  );

  /// The labels record id this device already knows, without minting one.
  Future<String?> knownLabelsRecordId() async =>
      (await _repository.snapshot())?.labelsRecordId;

  Future<String?> knownDevicesRecordId() async =>
      (await _repository.snapshot())?.devicesRecordId;

  /// The settings row as the record it becomes, or null before anything has
  /// written one.
  ///
  /// Null is not an empty record: an account that has never created a label
  /// or named a device has no row at all, and has nothing to push.
  Future<SettingsSnapshot?> snapshot() => _repository.snapshot();

  /// Records a labels record id learned from the account rather than minted
  /// here, without queueing anything.
  ///
  /// Used when a labels record arrives before the settings record explaining
  /// it. Without this the device would mint a second id for a set that
  /// already has one, and the account would carry two labels records.
  Future<void> adoptLabelsRecordId(String recordId) async {
    final current = await _repository.snapshot();
    await _repository.store(
      labelsRecordId: recordId,
      devicesRecordId: current?.devicesRecordId,
    );
  }

  /// The same adoption for device names, for the same reason.
  Future<void> adoptDevicesRecordId(String recordId) async {
    final current = await _repository.snapshot();
    await _repository.store(
      labelsRecordId: current?.labelsRecordId,
      devicesRecordId: recordId,
    );
  }

  /// Whether anyone has answered the "save your recovery kit" prompt.
  Future<bool> recoveryKitSaved() async =>
      (await _repository.snapshot())?.recoveryKitSaved ?? false;

  /// Records that the user says the kit is saved, and tells the account.
  ///
  /// Pushed as a settings change so the prompt stops on every device rather
  /// than once per device: it is the account's kit
  /// (`doc/adr/0020-key-management.md`).
  Future<void> markRecoveryKitSaved() async {
    final current = await _repository.snapshot();
    if (current?.recoveryKitSaved ?? false) return;

    await _transactor.run(() async {
      await _repository.store(
        labelsRecordId: current?.labelsRecordId,
        devicesRecordId: current?.devicesRecordId,
        recoveryKitSaved: true,
      );
      await _gateway.markDirty(RecordKind.settings);
    });
  }

  /// How long a trashed note is kept here before the account may drop it.
  ///
  /// Pushed as a settings change, because it is the account's window rather
  /// than this device's: devices running different windows would purge the
  /// same note at different times
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// Choosing the value that is already in force writes nothing. That is what
  /// keeps a fresh account's settings record absent when someone opens this
  /// screen and picks what it already shows.
  Future<void> setTrashWindow(Duration window) async {
    if (_current.trashWindow == window) return;
    await _change(trashWindowDays: window.inDays);
    _current = ClientSettings(
      trashWindow: window,
      snapshotCadence: _current.snapshotCadence,
    );
  }

  /// How long a record stays quiet before its snapshot is taken.
  ///
  /// The debounce ADR-0016 names, and an account setting for the same reason
  /// the window above is: how much history a note accumulates is a property
  /// of the account, not of whichever device happened to type into it.
  Future<void> setSnapshotCadence(Duration cadence) async {
    if (_current.snapshotCadence == cadence) return;
    await _change(snapshotCadenceSeconds: cadence.inSeconds);
    _current = ClientSettings(
      trashWindow: _current.trashWindow,
      snapshotCadence: cadence,
    );
  }

  /// Applies the settings record another device pushed.
  ///
  /// A blind overwrite, like every record except the ones that merge:
  /// snapshots arrive in sequence order, so the newest is simply the last one
  /// written. A field the snapshot does not carry leaves this device's own
  /// alone rather than clearing it, so a build that predates one of them
  /// cannot delete the account's pointers or reset its settings.
  ///
  /// The recovery-kit flag is the exception: it only ever goes from false to
  /// true. A device that has just answered the prompt but not yet pushed must
  /// not have that undone by an older snapshot arriving, and nothing in the
  /// app un-saves a kit.
  Future<void> applyRemote(SettingsSnapshot snapshot) async {
    final current = await _repository.snapshot();
    final merged = SettingsSnapshot(
      labelsRecordId: snapshot.labelsRecordId ?? current?.labelsRecordId,
      devicesRecordId: snapshot.devicesRecordId ?? current?.devicesRecordId,
      recoveryKitSaved:
          snapshot.recoveryKitSaved || (current?.recoveryKitSaved ?? false),
      trashWindowDays: snapshot.trashWindowDays ?? current?.trashWindowDays,
      snapshotCadenceSeconds:
          snapshot.snapshotCadenceSeconds ?? current?.snapshotCadenceSeconds,
    );
    await _repository.store(
      labelsRecordId: merged.labelsRecordId,
      devicesRecordId: merged.devicesRecordId,
      recoveryKitSaved: merged.recoveryKitSaved,
      trashWindowDays: merged.trashWindowDays,
      snapshotCadenceSeconds: merged.snapshotCadenceSeconds,
    );
    _current = ClientSettings.fromSnapshot(merged);
  }

  /// Writes one user-changed setting and tells the account, in one
  /// transaction.
  ///
  /// The pointers are carried across explicitly because forgetting one there
  /// would clear the account's; the settings themselves are left alone when
  /// null, which is what lets a caller name only the field it changed
  /// (`settings/data/settings_repository.dart`).
  Future<void> _change({int? trashWindowDays, int? snapshotCadenceSeconds}) {
    return _transactor.run(() async {
      final current = await _repository.snapshot();
      await _repository.store(
        labelsRecordId: current?.labelsRecordId,
        devicesRecordId: current?.devicesRecordId,
        trashWindowDays: trashWindowDays,
        snapshotCadenceSeconds: snapshotCadenceSeconds,
      );
      await _gateway.markDirty(RecordKind.settings);
    });
  }

  /// Reads a pointer, minting and publishing one when it is not there yet.
  ///
  /// The mint and the promise to push it commit together, so an account never
  /// ends up with a pointer no device will ever publish
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`). The caller is the
  /// handler that owns the address being read, resolving it inside whatever
  /// transaction that record's own change opened.
  Future<String> _mintIfAbsent(
    String? Function(SettingsSnapshot? current) read,
    Future<void> Function(String id, SettingsSnapshot? current) write,
  ) async {
    final current = await _repository.snapshot();
    final existing = read(current);
    if (existing != null) return existing;

    final id = _uuid.v4();
    await _transactor.run(() async {
      await write(id, current);
      await _gateway.markDirty(RecordKind.settings);
    });
    return id;
  }
}
