import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_times.dart';

/// 2031-05-17 12:00:00 UTC, in each unit the core answers.
const _seconds = 1936785600;
const _millis = _seconds * 1000;
final _instant = DateTime.utc(2031, 5, 17, 12);

void main() {
  group('millis on the status and the schedule', () {
    test('a status stamp of N millis is N millis after the epoch', () {
      final status = _status(
        lastSyncedAt: _millis,
        lastStallAt: _millis + 1,
        lastSuccessfulSyncAt: _millis + 2,
      );

      check(status.lastSyncedTime).equals(_local(_instant));
      check(
        status.lastStallTime,
      ).equals(_local(_instant.add(const Duration(milliseconds: 1))));
      check(
        status.lastSuccessfulSyncTime,
      ).equals(_local(_instant.add(const Duration(milliseconds: 2))));
    });

    test('each schedule instant is read in millis', () {
      final schedule = Schedule(
        passInFlight: false,
        nextPassAt: _millis,
        nextTransferAt: _millis + 1000,
        nextStatusChangeAt: _millis + 2000,
        nextTrashDueAt: _millis + 3000,
        lastTriedAt: _millis + 4000,
      );

      check(schedule.nextPassTime).equals(_local(_instant));
      check(schedule.nextTransferTime).equals(_local(_after(seconds: 1)));
      check(schedule.nextStatusChangeTime).equals(_local(_after(seconds: 2)));
      check(schedule.nextTrashDueTime).equals(_local(_after(seconds: 3)));
      check(schedule.lastTriedTime).equals(_local(_after(seconds: 4)));
    });
  });

  group('seconds on a note', () {
    test('a note stamp of N seconds is N seconds after the epoch', () {
      final note = _note(updatedAt: _seconds, trashedAt: _seconds + 60);

      check(note.updatedTime).equals(_local(_instant));
      check(note.trashedTime).equals(_local(_after(seconds: 60)));
    });
  });

  group('the server\'s text on a device and a key', () {
    test('a stamp with six fraction digits and Z is its instant', () {
      const stamp = '2031-05-17T12:00:00.000001Z';
      const device = Device(
        id: 'row',
        deviceId: 'device',
        createdAt: stamp,
        lastSeenAt: stamp,
        current: false,
      );
      const key = ApiKey(id: 'key', createdAt: stamp, lastUsedAt: stamp);
      final instant = _instant.add(const Duration(microseconds: 1));

      check(device.createdTime).equals(instant);
      check(device.lastSeenTime).equals(instant);
      check(key.createdTime).equals(instant);
      check(key.lastUsedTime).equals(instant);
    });

    test('a stamp that does not parse answers null', () {
      const device = Device(
        id: 'row',
        deviceId: 'device',
        createdAt: 'yesterday',
        lastSeenAt: 'not a time',
        current: false,
      );

      check(device.createdTime).isNull();
      check(device.lastSeenTime).isNull();
    });
  });

  group('an absent field answers null', () {
    test('on the status, the schedule, a note and a key', () {
      const key = ApiKey(id: 'key', createdAt: '2031-05-17T12:00:00Z');

      check(_status().lastSyncedTime).isNull();
      check(_status().lastStallTime).isNull();
      check(const Schedule(passInFlight: false).nextPassTime).isNull();
      check(_note().updatedTime).isNull();
      check(_note().trashedTime).isNull();
      check(key.lastUsedTime).isNull();
    });
  });
}

DateTime _after({required int seconds}) =>
    _instant.add(Duration(seconds: seconds));

/// The local [DateTime] of [instant]: what a millis or seconds reading
/// answers, and equal to it only when the zone matches too.
DateTime _local(DateTime instant) => instant.toLocal();

Status _status({
  int? lastSyncedAt,
  int? lastStallAt,
  int? lastSuccessfulSyncAt,
}) => Status(
  activity: Activity.idle,
  health: Health.healthy,
  loudness: Loudness.calm,
  severity: Severity.local,
  remedy: Remedy.none,
  systemicRemedy: Remedy.none,
  accountState: AccountState.ok,
  queued: 0,
  heldCount: 0,
  quarantinedCount: 0,
  notesWaitingForRoom: const [],
  notesWithPicturesTooLarge: const [],
  notesWithPicturesOwed: const [],
  hasUndeliveredWork: false,
  lastSyncedAt: lastSyncedAt,
  lastSuccessfulSyncAt: lastSuccessfulSyncAt,
  isStale: false,
  isStuck: false,
  lastAttemptFailed: false,
  lastPullFailed: false,
  isOffline: false,
  attachmentsNotOnDevice: 0,
  notesWithPicturesNotOnDevice: const [],
  stalledPictures: const [],
  lastStallAt: lastStallAt,
  notesWithPicturesNotStored: const [],
  trashedNotesWithPicturesNotStored: const [],
);

Note _note({int? updatedAt, int? trashedAt}) => Note(
  view: 0,
  title: '',
  lines: const [],
  labels: const [],
  attachments: const [],
  showsCheckboxes: false,
  uncheckedRows: const [],
  checkedRows: const [],
  pinned: false,
  archived: false,
  trashedAt: trashedAt,
  updatedAt: updatedAt,
  canUndo: false,
  canRedo: false,
);
