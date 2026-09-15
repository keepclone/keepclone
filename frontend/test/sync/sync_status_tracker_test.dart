import 'dart:async';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_activity_latch.dart';
import 'package:keepclone/sync/domain/sync_outcome.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/sync_status.dart';
import 'package:keepclone/sync/domain/sync_status_tracker.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

import '../support/test_services.dart';

void main() {
  final startedAt = DateTime.utc(2026, 8, 13, 12);

  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late SyncRepository syncRepository;
  late QuarantineRepository quarantine;
  late StreamController<SyncOutcome> outcomes;
  late ValueNotifier<bool> updateRequired;
  late ValueNotifier<bool> accountFull;
  late DateTime clock;
  late _FakeFloor floor;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    // Long enough never to fire on its own: a test that wants the buffer
    // taken calls the thing that takes it rather than racing a timer.
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    syncRepository = SyncRepository(database);
    quarantine = QuarantineRepository(database);
    // Broadcast, as the scheduler's is: a second tracker over the same
    // database is what the restart test needs, and a single-subscription
    // stream refuses the second listener.
    outcomes = StreamController<SyncOutcome>.broadcast();
    updateRequired = ValueNotifier<bool>(false);
    accountFull = ValueNotifier<bool>(false);
    clock = startedAt;
    floor = _FakeFloor();
  });

  tearDown(() async {
    await outcomes.close();
    updateRequired.dispose();
    accountFull.dispose();
    queue.dispose();
    await database.close();
  });

  SyncStatusTracker buildTracker() {
    final tracker = SyncStatusTracker(
      outcomes: outcomes.stream,
      updateRequired: updateRequired,
      accountFull: accountFull,
      syncRepository: syncRepository,
      quarantine: quarantine,
      recordGateway: services.gateway,
      blobs: services.blobStore,
      now: () => clock,
      activityLatch: (onChanged) =>
          SyncActivityLatch(onChanged: onChanged, schedule: floor.schedule),
    );
    addTearDown(tracker.dispose);
    return tracker;
  }

  /// Lets a published outcome reach the tracker, then waits for the read it
  /// queued. [SyncStatusTracker.refresh] chains behind whatever is already
  /// running, so awaiting it awaits that too.
  Future<SyncStatus> settle(SyncStatusTracker tracker) async {
    await pumpEventQueue();
    await tracker.refresh();
    return tracker.status.value;
  }

  Future<void> queueOneChange() async {
    await services.notes.createNote();
    await queue.flushAll();
  }

  /// Everything queued so far, gone the way a delivery takes it.
  Future<void> deliverEverythingQueued() async {
    final rows = await syncRepository.outboxRows();
    await syncRepository.forgetDelivered([for (final row in rows) row.localId]);
  }

  /// A picture sealed on this device, named by a note whose row has already
  /// been delivered: the moment this device owes only the bytes.
  Future<String> pictureOnADeliveredNote(int seed) async {
    final address = await services.blobService.attach(
      List<int>.generate(256, (i) => (i * 13 + seed) % 256),
    );
    final note = await services.notes.createNote();
    await services.notes.attach(
      note.id,
      NoteAttachment(
        ciphertextHash: address,
        mime: 'image/png',
        width: 40,
        height: 30,
      ),
    );
    await queue.flushAll();
    await deliverEverythingQueued();
    return address;
  }

  test('a device with nothing outstanding and no history is settled', () async {
    final status = await settle(buildTracker());

    check(status.health).equals(SyncHealth.healthy);
    check(status.lastSuccessfulSync).isNull();
    check(status.pendingChanges).equals(0);
  });

  test('a queued change is counted, and is not a health problem', () async {
    final tracker = buildTracker();
    await queueOneChange();

    final status = await settle(tracker);

    check(status.health).equals(SyncHealth.healthy);
    check(status.pendingChanges).equals(1);
    check(status.isSettled).isFalse();
  });

  group('a picture whose bytes have not reached the server', () {
    test('is undelivered work once its note row has gone', () async {
      final tracker = buildTracker();
      await pictureOnADeliveredNote(1);

      final status = await settle(tracker);

      check(status.pendingChanges).equals(0);
      check(status.activity).equals(SyncActivity.idle);
      check(status.undeliveredAttachmentBytes).isTrue();
      check(status.hasUndeliveredWork).isTrue();
    });

    test('is said to nobody but the exit: not health, not the badge, and '
        'the icon still settles', () async {
      final tracker = buildTracker();
      await pictureOnADeliveredNote(1);

      final status = await settle(tracker);

      check(status.health).equals(SyncHealth.healthy);
      check(status.loudness).equals(SyncLoudness.calm);
      check(status.remedy).equals(SyncRemedy.none);
      check(status.pendingChanges).equals(0);
      check(status.isSettled).isTrue();
    });

    test(
      'one the server refused as too large is not undelivered work',
      () async {
        final tracker = buildTracker();
        final address = await pictureOnADeliveredNote(1);
        await services.blobStore.markTooLarge(address);

        final status = await settle(tracker);

        check(status.undeliveredAttachmentBytes).isFalse();
        check(status.hasUndeliveredWork).isFalse();
      },
    );

    test('one no record names is not undelivered work', () async {
      final tracker = buildTracker();
      // Sealed by the picker and never entered on a note: the pass skips it
      // and the launch drop is what collects it.
      await services.blobService.attach(List<int>.generate(256, (i) => i));

      final status = await settle(tracker);

      check(status.undeliveredAttachmentBytes).isFalse();
      check(status.hasUndeliveredWork).isFalse();
    });

    test('one the server has confirmed is not undelivered work', () async {
      final tracker = buildTracker();
      final address = await pictureOnADeliveredNote(1);
      await services.blobStore.confirmUploaded(address);

      final status = await settle(tracker);

      check(status.undeliveredAttachmentBytes).isFalse();
    });

    test('the status does not move as the pictures go up one by one', () async {
      final tracker = buildTracker();
      final first = await pictureOnADeliveredNote(1);
      await pictureOnADeliveredNote(2);
      await pictureOnADeliveredNote(3);

      final withThree = await settle(tracker);
      await services.blobStore.confirmUploaded(first);
      final withTwo = await settle(tracker);

      check(withTwo).equals(withThree);
    });
  });

  test('a completed sync is remembered across a restart', () async {
    final first = buildTracker();
    outcomes.add(const SyncCompleted());
    await settle(first);
    await first.dispose();

    // A second tracker over the same database is what a relaunch is: it has
    // been told nothing, and the timestamp is the only thing that survived.
    final second = buildTracker();
    final status = await settle(second);

    check(status.lastSuccessfulSync).equals(startedAt);
    check(status.health).equals(SyncHealth.healthy);
  });

  test('a stored timestamp is reported before anything syncs', () async {
    final earlier = startedAt.subtract(const Duration(hours: 2));
    await syncRepository.saveLastSuccessfulSync(earlier);

    final status = await settle(buildTracker());

    check(status.lastSuccessfulSync).equals(earlier);
    check(status.health).equals(SyncHealth.healthy);
  });

  test('a value that will not parse reads as never synced', () async {
    await database
        .into(database.keyValueEntries)
        .insert(
          KeyValueEntriesCompanion.insert(
            key: 'last_successful_sync',
            value: 'the day before yesterday',
          ),
        );

    final status = await settle(buildTracker());

    check(status.lastSuccessfulSync).isNull();
  });

  test('being offline is quiet, and gets louder on time alone', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    await settle(tracker);

    clock = startedAt.add(const Duration(hours: 23));
    outcomes.add(const SyncUnreachable());
    final quiet = await settle(tracker);
    check(quiet.health).equals(SyncHealth.blocked);
    check(quiet.loudness).equals(SyncLoudness.calm);

    // Nothing about the device changed; only the clock did.
    clock = startedAt.add(const Duration(hours: 25));
    check((await settle(tracker)).loudness).equals(SyncLoudness.warn);

    clock = startedAt.add(const Duration(days: 8));
    check((await settle(tracker)).loudness).equals(SyncLoudness.alarm);
  });

  test('a device that has never synced escalates too', () async {
    final tracker = buildTracker();
    check((await settle(tracker)).health).equals(SyncHealth.healthy);

    clock = startedAt.add(const Duration(hours: 25));

    final stale = await settle(tracker);
    check(stale.health).equals(SyncHealth.blocked);
    check(stale.loudness).equals(SyncLoudness.warn);
  });

  test(
    'a failure that is not connectivity blocks until one succeeds',
    () async {
      final tracker = buildTracker();
      outcomes.add(SyncFailed(StateError('no keyring'), StackTrace.current));

      final failed = await settle(tracker);
      check(failed.health).equals(SyncHealth.blocked);
      check(failed.remedy).equals(SyncRemedy.syncNow);

      outcomes.add(const SyncCompleted());
      check((await settle(tracker)).health).equals(SyncHealth.healthy);
    },
  );

  test('a rejected session and a skipped attempt change nothing', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    await settle(tracker);

    outcomes.add(const SyncSessionRejected());
    outcomes.add(const SyncSkipped(SyncSkipReason.suspended));

    final status = await settle(tracker);
    check(status.health).equals(SyncHealth.healthy);
    check(status.lastSuccessfulSync).equals(startedAt);
  });

  test('being below the API floor needs attention while it stands', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    await settle(tracker);

    updateRequired.value = true;

    final status = await settle(tracker);
    check(status.health).equals(SyncHealth.broken);
    check(status.severity).equals(SyncSeverity.systemic);
    check(status.remedy).equals(SyncRemedy.updateTheApp);
  });

  test('a full account carries the records waiting for room, and not the '
      'held ones', () async {
    final tracker = buildTracker();
    final waiting = await services.notes.createNote();
    final held = await services.notes.createNote();
    await queue.flushAll();
    final heldRow = (await syncRepository.outboxRows()).firstWhere(
      (row) => row.recordId == held.id,
    );
    await syncRepository.holdRows([heldRow.localId], OutboxHold.conflict);

    accountFull.value = true;
    final status = await settle(tracker);

    check(status.health).equals(SyncHealth.broken);
    check(status.remedy).equals(SyncRemedy.freeSpace);
    check(status.severity).equals(SyncSeverity.local);
    check(status.waitingRecordIds).deepEquals([waiting.id]);
  });

  test('an account with room carries none, so an edit republishes nothing '
      'it did not already', () async {
    final tracker = buildTracker();
    await services.notes.createNote();
    await queue.flushAll();

    final status = await settle(tracker);

    check(status.waitingRecordIds).isEmpty();

    accountFull.value = true;
    check((await settle(tracker)).waitingRecordIds).length.equals(1);
    accountFull.value = false;
    check((await settle(tracker)).waitingRecordIds).isEmpty();
  });

  test('a quarantined version is counted and coloured by its kind', () async {
    await quarantine.hold(
      seq: 12,
      recordId: 'record-1',
      kind: RecordKind.devices,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: undecryptableEnvelope,
      failedInAppVersion: '1.0.0',
    );

    final status = await settle(buildTracker());

    check(status.quarantinedVersions).equals(1);
    check(status.health).equals(SyncHealth.broken);
    check(status.severity).equals(SyncSeverity.systemic);
    check(status.remedy).equals(SyncRemedy.syncNow);
  });

  test('what the engine says it is doing reaches the status', () async {
    final tracker = buildTracker();
    await settle(tracker);

    tracker.reportActivity(SyncActivity.uploading);

    // Published straight away, without another read: the facts behind it
    // have not changed, only what is being done about them.
    check(tracker.status.value.activity).equals(SyncActivity.uploading);
  });

  test('and it stays visible until the floor lifts', () async {
    final tracker = buildTracker();
    await settle(tracker);

    tracker.reportActivity(SyncActivity.uploading);
    // The whole flush finished inside the floor, which is the ordinary case
    // against a nearby server.
    tracker.reportActivity(SyncActivity.idle);
    check(tracker.status.value.activity).equals(SyncActivity.uploading);

    floor.expire();
    check(tracker.status.value.activity).equals(SyncActivity.idle);
  });

  test('an upload on the transfer pass shows as uploading, and stays so '
      'across a flush that ends while it runs', () async {
    final tracker = buildTracker();
    await settle(tracker);

    tracker.reportTransferActivity(SyncActivity.uploading);
    tracker.reportActivity(SyncActivity.downloading);
    tracker.reportActivity(SyncActivity.idle);
    floor.expire();

    check(tracker.status.value.activity).equals(SyncActivity.uploading);

    tracker.reportTransferActivity(SyncActivity.idle);
    floor.expire();

    check(tracker.status.value.activity).equals(SyncActivity.idle);
  });

  test('and a flush still uploading its edits is not settled by the pass '
      'ending', () async {
    final tracker = buildTracker();
    await settle(tracker);

    tracker.reportActivity(SyncActivity.uploading);
    tracker.reportTransferActivity(SyncActivity.uploading);
    tracker.reportTransferActivity(SyncActivity.idle);
    floor.expire();

    check(tracker.status.value.activity).equals(SyncActivity.uploading);
  });

  test('an attempt with no work leaves the icon settled', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    final settled = await settle(tracker);

    // The engine reports the phases it has work for and the idle it always
    // has, which is what an empty five-second poll amounts to.
    tracker.reportActivity(SyncActivity.idle);

    check(tracker.status.value).equals(settled);
    check(floor.isRunning).isFalse();
  });

  test('a floor still pending does not outlive the tracker', () async {
    final tracker = buildTracker();
    await settle(tracker);
    tracker.reportActivity(SyncActivity.downloading);
    check(floor.isRunning).isTrue();

    await tracker.dispose();

    check(floor.isRunning).isFalse();
  });

  test('the status survives a read that fails', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    final settled = await settle(tracker);

    // A closed database is the shape every read failure has here: the
    // status goes stale rather than taking the app down with it.
    await database.close();
    await tracker.refresh();

    check(tracker.status.value).equals(settled);

    // The tearDown closes it again, which drift accepts.
  });
}

/// The activity floor, driven by hand.
///
/// A test that waits a real second is a test that will one day wait two, and
/// the floor is the one thing here that is deliberately slower than the code
/// it delays.
class _FakeFloor {
  void Function()? _pending;

  bool get isRunning => _pending != null;

  Timer schedule(Duration delay, void Function() action) {
    _pending = action;
    return _FakeTimer(() => _pending = null);
  }

  void expire() {
    final action = _pending;
    _pending = null;
    action?.call();
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this._onCancel);

  final void Function() _onCancel;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() {
    _active = false;
    _onCancel();
  }
}
