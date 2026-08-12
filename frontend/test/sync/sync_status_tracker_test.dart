import 'dart:async';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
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
  late DateTime clock;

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
    clock = startedAt;
  });

  tearDown(() async {
    await outcomes.close();
    updateRequired.dispose();
    queue.dispose();
    await database.close();
  });

  SyncStatusTracker buildTracker() {
    final tracker = SyncStatusTracker(
      outcomes: outcomes.stream,
      updateRequired: updateRequired,
      syncRepository: syncRepository,
      quarantine: quarantine,
      recordGateway: services.gateway,
      now: () => clock,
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

  test('a device with nothing outstanding and no history is settled', () async {
    final status = await settle(buildTracker());

    check(status.state).equals(SyncState.synced);
    check(status.lastSuccessfulSync).isNull();
    check(status.pendingChanges).equals(0);
  });

  test('a queued change is waiting, and is counted', () async {
    final tracker = buildTracker();
    await queueOneChange();

    final status = await settle(tracker);

    check(status.state).equals(SyncState.waiting);
    check(status.pendingChanges).equals(1);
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
    check(status.state).equals(SyncState.synced);
  });

  test('a stored timestamp is reported before anything syncs', () async {
    final earlier = startedAt.subtract(const Duration(hours: 2));
    await syncRepository.saveLastSuccessfulSync(earlier);

    final status = await settle(buildTracker());

    check(status.lastSuccessfulSync).equals(earlier);
    check(status.state).equals(SyncState.synced);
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

  test('being offline escalates once a day has passed', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    await settle(tracker);

    clock = startedAt.add(const Duration(hours: 23));
    outcomes.add(const SyncUnreachable());
    check((await settle(tracker)).state).equals(SyncState.waiting);

    clock = startedAt.add(const Duration(hours: 25));
    check((await settle(tracker)).state).equals(SyncState.attention);
  });

  test('a device that has never synced escalates too', () async {
    final tracker = buildTracker();
    check((await settle(tracker)).state).equals(SyncState.synced);

    clock = startedAt.add(const Duration(hours: 25));

    check((await settle(tracker)).state).equals(SyncState.attention);
  });

  test('a failure that is not connectivity needs attention at once', () async {
    final tracker = buildTracker();
    outcomes.add(SyncFailed(StateError('no keyring'), StackTrace.current));

    final failed = await settle(tracker);
    check(failed.state).equals(SyncState.attention);
    check(failed.remedy).equals(SyncRemedy.syncNow);

    outcomes.add(const SyncCompleted());
    check((await settle(tracker)).state).equals(SyncState.synced);
  });

  test('a rejected session and a skipped attempt change nothing', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    await settle(tracker);

    outcomes.add(const SyncSessionRejected());
    outcomes.add(const SyncSkipped(SyncSkipReason.suspended));

    final status = await settle(tracker);
    check(status.state).equals(SyncState.synced);
    check(status.lastSuccessfulSync).equals(startedAt);
  });

  test('being below the API floor needs attention while it stands', () async {
    final tracker = buildTracker();
    outcomes.add(const SyncCompleted());
    await settle(tracker);

    updateRequired.value = true;

    final status = await settle(tracker);
    check(status.state).equals(SyncState.attention);
    check(status.severity).equals(SyncSeverity.systemic);
    check(status.remedy).equals(SyncRemedy.updateTheApp);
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
    check(status.state).equals(SyncState.attention);
    check(status.severity).equals(SyncSeverity.systemic);
    check(status.remedy).equals(SyncRemedy.syncNow);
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
